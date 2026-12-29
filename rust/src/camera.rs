//! Source coordinates are normalized. All animation clocks run in edited milliseconds.
//! The finite zoom envelope already contains a spring, so only pans get a live spring.
use std::sync::OnceLock;

const MOTION_STEP: f64 = 1000.0 / 60.0;
const SAMPLE_STEP: f64 = 1000.0 / 240.0;
const ZOOM_IN: f64 = 1522.575;
const ZOOM_OUT: f64 = 1015.05;
const MERGE_GAP: f64 = 2500.0;
const CONNECT_GAP: f64 = 500.0;
const PAN_DURATION: f64 = 1000.0;
const SAFE_INSET: f64 = 0.25;
const DELAY: f64 = 500.0;
const MIN_LEAD: f64 = 500.0;
const RING_MS: f64 = 400.0;

#[repr(C)]
#[derive(Clone, Copy)]
pub struct CameraTrackConfig {
    pub start_ms: f64,
    pub end_ms: f64,
    pub speed: f64,
    pub fps: u32,
    pub zoom_percent: u32,
    pub smoothing: u32,
    pub camera_mode: u32,
    pub auto_zoom: u32,
    pub cursor: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct TracePointC {
    pub time_ms: f64,
    pub x: f64,
    pub y: f64,
    pub click: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct ManualRegionC {
    pub start_ms: f64,
    pub end_ms: f64,
    pub x: f64,
    pub y: f64,
}

#[repr(C)]
#[derive(Clone, Copy, Default, Debug)]
pub struct CameraFrameC {
    pub scale: f32,
    pub focus_x: f32,
    pub focus_y: f32,
    pub cursor_x: f32,
    pub cursor_y: f32,
    pub cursor_visible: u32,
    pub cursor_scale: f32,
    pub click_x: f32,
    pub click_y: f32,
    pub click_age_ms: i32,
}

fn lerp(from: f64, to: f64, mix: f64) -> f64 {
    from + (to - from) * mix
}

#[derive(Clone, Copy, Debug)]
struct Point {
    x: f64,
    y: f64,
}

impl Point {
    const CENTER: Self = Self { x: 0.5, y: 0.5 };

    fn clamp(self, scale: f64) -> Self {
        let margin = 0.5 / scale;
        Self {
            x: self.x.clamp(margin, 1.0 - margin),
            y: self.y.clamp(margin, 1.0 - margin),
        }
    }

    fn mix(self, other: Self, amount: f64) -> Self {
        Self {
            x: lerp(self.x, other.x, amount),
            y: lerp(self.y, other.y, amount),
        }
    }

    fn follow(self, cursor: Self, scale: f64) -> Self {
        let radius = (0.5 - SAFE_INSET) / scale;
        let move_axis = |center: f64, position: f64| {
            if (center - position).abs() > radius {
                position
            } else {
                center
            }
        };
        Self {
            x: move_axis(self.x, cursor.x),
            y: move_axis(self.y, cursor.y),
        }
        .clamp(scale)
    }
}

impl TracePointC {
    fn point(&self) -> Point {
        Point {
            x: self.x.clamp(0.0, 1.0),
            y: self.y.clamp(0.0, 1.0),
        }
    }
}

fn cursor_at(trace: &[TracePointC], time: f64) -> Point {
    let index = trace.partition_point(|sample| sample.time_ms <= time);
    if index == 0 {
        return trace.first().map_or(Point::CENTER, TracePointC::point);
    }
    let before = trace[index - 1];
    let Some(after) = trace.get(index) else {
        return before.point();
    };
    let mix = (time - before.time_ms) / (after.time_ms - before.time_ms);
    before.point().mix(after.point(), mix)
}

// Solve the X coordinate of cubic-bezier(.16, 1, .3, 1) before evaluating Y.
fn ease_out_zoom(progress: f64) -> f64 {
    let target = progress.clamp(0.0, 1.0);
    let curve = |u: f64| 0.48 * u * (1.0 - u).powi(2) + 0.9 * u * u * (1.0 - u) + u.powi(3);
    let mut u = target;
    for _ in 0..8 {
        let error = curve(u) - target;
        if error.abs() < 1e-6 {
            break;
        }
        let derivative = 0.48 * (1.0 - u).powi(2) + 0.84 * (1.0 - u) * u + 2.1 * u * u;
        u -= error / derivative;
    }
    u = u.clamp(0.0, 1.0);
    let (mut lower, mut upper) = (0.0, 1.0);
    for _ in 0..10 {
        let error = curve(u) - target;
        if error.abs() < 1e-6 {
            break;
        }
        if error < 0.0 {
            lower = u
        } else {
            upper = u
        }
        u = (lower + upper) / 2.0;
    }
    1.0 - (1.0 - u).powi(3)
}

#[derive(Clone, Copy)]
struct SpringConfig {
    stiffness: f64,
    damping: f64,
    mass: f64,
    rest_delta: f64,
    rest_speed: f64,
}

const CAMERA: SpringConfig = SpringConfig {
    stiffness: 100.0,
    damping: 21.0,
    mass: 1.0,
    rest_delta: 0.0005,
    rest_speed: 0.015,
};

fn cursor_config(smoothing: u32) -> SpringConfig {
    let factor = smoothing as f64 / 100.0;
    let (stiffness, damping, mass) = if factor <= 0.5 {
        let mix = factor / 0.5;
        (760.0 - mix * 420.0, 34.0 + mix * 24.0, 0.85 + mix * 0.55)
    } else {
        let mix = (factor - 0.5) / 1.5;
        (340.0 - mix * 180.0, 58.0 + mix * 22.0, 1.35 + mix * 0.45)
    };
    SpringConfig {
        stiffness: stiffness * 1.12,
        damping,
        mass,
        rest_delta: 0.0002,
        rest_speed: 0.01,
    }
}

#[derive(Default)]
struct Spring {
    value: f64,
    velocity: f64,
}

impl Spring {
    fn new(value: f64) -> Self {
        Self {
            value,
            velocity: 0.0,
        }
    }

    fn advance(&mut self, target: f64, step_ms: f64, config: SpringConfig) -> f64 {
        let delta = target - self.value;
        if delta.abs() <= config.rest_delta && self.velocity.abs() <= config.rest_speed {
            *self = Self::new(target);
            return target;
        }
        let omega = (config.stiffness / config.mass).sqrt();
        let ratio = config.damping / (2.0 * (config.stiffness * config.mass).sqrt());
        let decay = ratio * omega;
        let slope = decay * delta - self.velocity;
        let frequency = omega * (1.0 - ratio * ratio).abs().sqrt();
        let position = |seconds: f64| {
            let phase = frequency * seconds;
            let displacement = if ratio < 1.0 {
                slope / frequency * phase.sin() + delta * phase.cos()
            } else if ratio == 1.0 {
                delta + slope * seconds
            } else {
                let phase = phase.min(300.0);
                slope / frequency * phase.sinh() + delta * phase.cosh()
            };
            target - (-decay * seconds).exp() * displacement
        };
        let seconds = step_ms / 1000.0;
        let current = position(seconds);
        // Match Recordly's forward difference, including the guard on a moving goal.
        let epsilon = 0.0001;
        let velocity = (position(seconds + epsilon) - current) / epsilon;
        let crossed = (delta >= 0.0 && current > target) || (delta <= 0.0 && current < target);
        let settled =
            (target - current).abs() <= config.rest_delta && velocity.abs() <= config.rest_speed;
        if settled || (ratio >= 1.0 && crossed) {
            *self = Self::new(target);
        } else {
            self.value = current;
            self.velocity = velocity;
        }
        self.value
    }
}

struct Profile(Vec<f64>);

impl Profile {
    fn new(duration: f64) -> Self {
        let mut samples = vec![0.0];
        let mut spring = Spring::new(0.0);
        for i in 1..=((duration + 3000.0) / SAMPLE_STEP).ceil() as usize {
            let time = i as f64 * SAMPLE_STEP;
            let value = spring.advance(ease_out_zoom(time / duration), SAMPLE_STEP, CAMERA);
            samples.push(value);
            if time >= duration && value >= 0.999 {
                break;
            }
        }
        let final_value = spring.value;
        for value in &mut samples {
            *value = (*value / final_value).clamp(0.0, 1.0);
        }
        Self(samples)
    }

    fn duration(&self) -> f64 {
        (self.0.len() - 1) as f64 * SAMPLE_STEP
    }

    fn sample(&self, elapsed: f64) -> f64 {
        let position = elapsed.max(0.0) / SAMPLE_STEP;
        let index = position.floor() as usize;
        if index >= self.0.len() - 1 {
            return 1.0;
        }
        lerp(self.0[index], self.0[index + 1], position.fract())
    }
}

fn profiles() -> &'static (Profile, Profile) {
    static RAMPS: OnceLock<(Profile, Profile)> = OnceLock::new();
    RAMPS.get_or_init(|| (Profile::new(ZOOM_IN), Profile::new(ZOOM_OUT)))
}

#[derive(Clone, Copy)]
struct Span {
    start: f64,
    end: f64,
    focus: Point,
}

impl Span {
    fn contains(&self, time: f64) -> bool {
        self.start <= time && time < self.end
    }
}

// The four-column CSV records pulses, without button-up events. Rank these
// using Recordly's movement heuristic for text selection, menus and dwell.
fn click_priority(trace: &[TracePointC], click: TracePointC) -> u32 {
    let start = trace.partition_point(|sample| sample.time_ms <= click.time_ms + 100.0);
    let moves = trace[start..]
        .iter()
        .take_while(|sample| sample.time_ms <= click.time_ms + 2000.0)
        .filter(|sample| sample.click == 0);
    let mut distance = 0.0_f64;
    let (mut total_x, mut total_y, mut last_y) = (0.0, 0.0, 0.0);
    let mut count = 0;
    for sample in moves {
        let dx = (sample.x - click.x).abs();
        last_y = sample.y - click.y;
        distance = distance.max(dx.hypot(last_y));
        total_x += dx;
        total_y += last_y.abs();
        count += 1;
    }
    if count < 3 || distance < 0.02 {
        1100
    } else if last_y > 0.03 && total_y > total_x * 1.5 {
        1200
    } else if total_x > 0.03 && total_x > total_y * 1.8 {
        1300
    } else {
        900
    }
}

fn regions(
    clicks: &[TracePointC],
    trace: &[TracePointC],
    manual: &[Span],
    total: f64,
) -> Vec<Span> {
    let (entry, exit) = profiles();
    let lead = entry.duration().max(1000.0);
    let mut clusters = Vec::<Span>::new();
    let mut priority = 0;
    for click in clicks {
        let score = click_priority(trace, *click);
        if let Some(last) = clusters.last_mut() {
            if click.time_ms - last.end <= MERGE_GAP {
                last.end = click.time_ms;
                if score > priority {
                    last.focus = click.point();
                    priority = score;
                }
                continue;
            }
        }
        priority = score;
        clusters.push(Span {
            start: click.time_ms,
            end: click.time_ms,
            focus: click.point(),
        });
    }
    clusters.retain(|cluster| {
        !manual
            .iter()
            .any(|span| cluster.start < span.end && cluster.end >= span.start)
    });
    let mut blocks = Vec::new();
    let mut previous_end = 0.0;
    for (i, cluster) in clusters.iter().enumerate() {
        let mut start = (cluster.start - lead).floor().max(previous_end);
        let mut limit = total;
        for reserved in manual {
            if reserved.end <= cluster.start {
                start = start.max(reserved.end)
            }
            if reserved.start > cluster.end {
                limit = limit.min(reserved.start)
            }
        }
        let hold_until = cluster.end + ZOOM_IN;
        let mut end = (hold_until + exit.duration()).ceil().min(limit);
        if let Some(next) = clusters.get(i + 1) {
            end = end.min(cluster.end.max((next.start - lead).floor()));
        }
        start = start.ceil();
        end = end.floor();
        if end <= start {
            continue;
        }
        let slack = (cluster.start - start - MIN_LEAD).floor().max(0.0);
        let latest = limit.floor().min(end + slack);
        blocks.push((
            Span {
                start,
                end,
                focus: cluster.focus,
            },
            latest,
        ));
        previous_end = end;
    }
    let mut next_start = total;
    for (block, latest) in blocks.iter_mut().rev() {
        let shift = DELAY.min(latest.min(next_start) - block.end);
        block.start += shift;
        block.end += shift;
        next_start = block.start;
    }
    blocks.into_iter().map(|(block, _)| block).collect()
}

struct Chain {
    start: f64,
    end: f64,
    blocks: Vec<Span>,
}

impl Chain {
    fn strength(&self, time: f64) -> f64 {
        if time <= self.start || time >= self.end {
            return 0.0;
        }
        let (entry, exit) = profiles();
        entry.sample(time - self.start) * (1.0 - exit.sample(time - self.end + exit.duration()))
    }
}

fn connect(blocks: Vec<Span>, manual: &[Span], duration: f64) -> Vec<Chain> {
    let mut chains = Vec::<Chain>::new();
    for block in blocks {
        if let Some(chain) = chains.last_mut() {
            let gap = block.start - chain.end;
            let reserved = manual
                .iter()
                .any(|span| span.start < block.start && span.end > chain.end);
            if (0.0..=CONNECT_GAP).contains(&gap) && !reserved {
                chain.blocks.push(block);
                chain.end = block.end;
                continue;
            }
        }
        chains.push(Chain {
            start: block.start,
            end: block.end,
            blocks: vec![block],
        });
    }
    for i in 0..chains.len() {
        let limit = chains.get(i + 1).map_or(duration, |next| next.start);
        let chain = &mut chains[i];
        if chain.blocks.len() > 1 {
            let last = chain.blocks.last().unwrap();
            let release = (last.start + profiles().1.duration()).min(duration);
            if release <= limit
                && !manual
                    .iter()
                    .any(|span| span.start < release && span.end > chain.end)
            {
                chain.end = chain.end.max(release);
            }
        }
    }
    chains
}

struct PointSpring {
    x: Spring,
    y: Spring,
}

impl PointSpring {
    fn new(point: Point) -> Self {
        Self {
            x: Spring::new(point.x),
            y: Spring::new(point.y),
        }
    }

    fn step(&mut self, target: Point, config: SpringConfig) -> Point {
        Point {
            x: self.x.advance(target.x, MOTION_STEP, config),
            y: self.y.advance(target.y, MOTION_STEP, config),
        }
    }
}

#[derive(Clone, Copy)]
struct Motion {
    strength: f64,
    focus: Point,
    cursor: Point,
}

struct Follower {
    goal: Point,
    spring: PointSpring,
    index: usize,
    pan_origin: Option<Point>,
    depth: Spring,
}

impl Follower {
    fn new(focus: Point, scale: f64) -> Self {
        Self {
            goal: focus,
            spring: PointSpring::new(focus),
            index: 0,
            pan_origin: None,
            depth: Spring::new(scale),
        }
    }

    fn step(&mut self, chain: &Chain, time: f64, cursor: Point, scale: f64) -> Point {
        // Freeze the safe-zone goal on release. The camera spring can still settle.
        let descending = chain.strength(time + 0.5) < chain.strength(time - 0.5);
        let mut progress = 1.0;
        while let Some(next) = chain.blocks.get(self.index + 1) {
            let current = chain.blocks[self.index];
            let start = if next.start == current.end {
                (current.end - PAN_DURATION).max(current.start)
            } else {
                current.end
            };
            if time < start {
                break;
            }
            if self.pan_origin.is_none() {
                self.pan_origin = Some(self.goal);
                self.goal = next.focus.clamp(scale);
            }
            if time < next.start {
                progress = ease_out_zoom((time - start) / (next.start - start));
                break;
            }
            self.pan_origin = None;
            self.index += 1;
        }
        if !descending {
            self.goal = self.goal.follow(cursor, scale);
        }
        let target = self
            .pan_origin
            .map_or(self.goal, |origin| origin.mix(self.goal, progress));
        self.spring.step(target, CAMERA).clamp(scale)
    }
}

struct Clock<'a> {
    trace: &'a [TracePointC],
    chains: &'a [Chain],
    follower: Option<Follower>,
    cursor: PointSpring,
    config: CameraTrackConfig,
}

impl Clock<'_> {
    fn sample(&mut self, index: usize) -> Motion {
        let time = index as f64 * MOTION_STEP;
        let raw = cursor_at(self.trace, time);
        let cursor = if self.config.smoothing == 0 {
            raw
        } else {
            let smoothed = self.cursor.step(raw, cursor_config(self.config.smoothing));
            Point {
                x: smoothed.x.clamp(0.0, 1.0),
                y: smoothed.y.clamp(0.0, 1.0),
            }
        };
        let neutral = Motion {
            strength: 0.0,
            focus: Point::CENTER,
            cursor,
        };
        let index = self.chains.partition_point(|chain| chain.end <= time);
        let Some(chain) = self.chains.get(index) else {
            return neutral;
        };
        let strength = chain.strength(time);
        if strength <= f64::EPSILON {
            self.follower = None;
            return neutral;
        }
        let scale = self.config.zoom_percent as f64 / 100.0;
        let follower = self.follower.get_or_insert_with(|| {
            let initial = chain.blocks[0].focus.clamp(scale).follow(raw, scale);
            Follower::new(initial, scale)
        });
        // All automatic regions share the project's depth. Carry that state
        // across a connected pan, without spring-filtering the envelope twice.
        let depth = follower.depth.advance(scale, MOTION_STEP, CAMERA);
        let focus = follower.step(chain, time, raw, depth);
        Motion {
            strength,
            focus,
            cursor,
        }
    }
}

fn classic_scale(percent: u32, age_ms: f64) -> f64 {
    let age = age_ms as u64;
    let ramp = age.min(250).min(1750_u64.saturating_sub(age));
    let delta = u64::from(percent - 100) * ramp * ramp * (750 - 2 * ramp) / 15_625_000;
    (100 + delta) as f64 / 100.0
}

pub(crate) fn plan(
    config: CameraTrackConfig,
    samples: &[TracePointC],
    overrides: &[ManualRegionC],
    output: &mut [CameraFrameC],
) -> bool {
    let total = (config.end_ms - config.start_ms) / config.speed;
    if !config.start_ms.is_finite()
        || config.start_ms < 0.0
        || !total.is_finite()
        || total <= 0.0
        || total > 86_400_000.0
        || !(0.25..=4.0).contains(&config.speed)
        || !(1..=60).contains(&config.fps)
        || !(100..=400).contains(&config.zoom_percent)
        || config.smoothing > 95
        || config.camera_mode > 1
        || output.is_empty()
        || output.len() > (total * config.fps as f64 / 1000.0 - 1e-6).ceil().max(1.0) as usize
        || samples.iter().any(|sample| {
            !sample.time_ms.is_finite() || !sample.x.is_finite() || !sample.y.is_finite()
        })
        || samples
            .windows(2)
            .any(|pair| pair[0].time_ms > pair[1].time_ms)
        || overrides.iter().any(|span| {
            !span.start_ms.is_finite()
                || !span.end_ms.is_finite()
                || !span.x.is_finite()
                || !span.y.is_finite()
                || span.start_ms >= span.end_ms
        })
    {
        return false;
    }

    let edited = |time: f64| (time - config.start_ms) / config.speed;
    if samples.iter().any(|sample| !edited(sample.time_ms).is_finite())
        || overrides
            .iter()
            .any(|span| !edited(span.start_ms).is_finite() || !edited(span.end_ms).is_finite())
    {
        return false;
    }
    let trace: Vec<_> = samples
        .iter()
        .map(|sample| TracePointC {
            time_ms: edited(sample.time_ms),
            ..*sample
        })
        .collect();
    let mut manual: Vec<_> = overrides
        .iter()
        .map(|span| Span {
            start: edited(span.start_ms),
            end: edited(span.end_ms),
            focus: Point {
                x: span.x.clamp(0.0, 1.0),
                y: span.y.clamp(0.0, 1.0),
            },
        })
        .collect();
    manual.sort_by(|left, right| left.start.total_cmp(&right.start));
    let clicks: Vec<_> = trace
        .iter()
        .copied()
        .filter(|sample| sample.click != 0 && (0.0..total).contains(&sample.time_ms))
        .collect();
    let chains = if config.auto_zoom != 0 && config.camera_mode == 0 {
        connect(regions(&clicks, &trace, &manual, total), &manual, total)
    } else {
        Vec::new()
    };
    let mut clock = Clock {
        trace: &trace,
        chains: &chains,
        follower: None,
        cursor: PointSpring::new(cursor_at(&trace, 0.0)),
        config,
    };
    let mut upper_index = 0;
    let mut upper = clock.sample(0);
    let mut lower = upper;
    let mut last_click = None;
    let mut click_position = Point::CENTER;
    let mut next_click = 0;
    let frame_ms = 1000.0 / config.fps as f64;
    let target = config.zoom_percent as f64 / 100.0;
    let classic = config.camera_mode == 1;
    let mut classic_cursor = upper.cursor;
    for (i, frame) in output.iter_mut().enumerate() {
        let time = i as f64 * 1000.0 / config.fps as f64;
        let tick = time / MOTION_STEP;
        while (upper_index as f64) < tick - 1e-7 {
            lower = upper;
            upper_index += 1;
            upper = clock.sample(upper_index);
        }
        let mix = (1.0 + tick - upper_index as f64).clamp(0.0, 1.0);
        let mut cursor = lower.cursor.mix(upper.cursor, mix);
        let mut focus = lower.focus.mix(upper.focus, mix);
        let strength = lerp(lower.strength, upper.strength, mix);
        let mut scale = 1.0 + (target - 1.0) * strength;
        let reserved = manual.iter().rev().find(|span| span.contains(time));
        let mut raw = cursor_at(&trace, time);
        let mut received = false;
        while let Some(click) = clicks.get(next_click) {
            let pending = if classic {
                click.time_ms >= time + frame_ms - 1e-7
            } else {
                click.time_ms > time + 1e-7
            };
            if pending {
                break;
            }
            next_click += 1;
            if reserved.is_some() || (classic && received) {
                continue;
            }
            received = true;
            last_click = Some(if classic { time.round() } else { click.time_ms });
            click_position = click.point();
            raw = click_position;
        }
        let age = last_click.map_or(f64::INFINITY, |stamp| {
            if classic {
                time.round() - stamp
            } else {
                (time - stamp).max(0.0)
            }
        });
        if classic {
            if let Some(span) = reserved {
                raw = span.focus
            }
            classic_cursor = if i == 0 {
                raw
            } else {
                raw.mix(classic_cursor, config.smoothing as f64 / 100.0)
            };
            cursor = classic_cursor;
            if config.auto_zoom != 0 && last_click.is_some() {
                scale = classic_scale(config.zoom_percent, age);
                focus = click_position;
            }
        }
        if let Some(span) = reserved {
            scale = target;
            focus = span.focus;
        }
        let visible = config.cursor != 0 && !trace.is_empty() && reserved.is_none();
        let ring = visible && age < RING_MS;
        let bounce = if age < 180.0 {
            (std::f64::consts::PI * age / 180.0).sin()
        } else {
            0.0
        };
        *frame = CameraFrameC {
            scale: scale as f32,
            focus_x: focus.x as f32,
            focus_y: focus.y as f32,
            cursor_x: cursor.x as f32,
            cursor_y: cursor.y as f32,
            cursor_visible: u32::from(visible),
            cursor_scale: (1.0 - 0.1 * bounce) as f32,
            click_x: click_position.x as f32,
            click_y: click_position.y as f32,
            click_age_ms: if ring { age.floor() as i32 } else { -1 },
        };
    }
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    fn config() -> CameraTrackConfig {
        CameraTrackConfig {
            start_ms: 0.0,
            end_ms: 8000.0,
            speed: 1.0,
            fps: 60,
            zoom_percent: 180,
            smoothing: 65,
            camera_mode: 0,
            auto_zoom: 1,
            cursor: 1,
        }
    }

    fn sample(time_ms: f64, x: f64, y: f64, click: bool) -> TracePointC {
        TracePointC {
            time_ms,
            x,
            y,
            click: u32::from(click),
        }
    }

    fn track(
        settings: CameraTrackConfig,
        trace: &[TracePointC],
        spans: &[ManualRegionC],
    ) -> Vec<CameraFrameC> {
        let seconds = (settings.end_ms - settings.start_ms) / settings.speed / 1000.0;
        let mut frames =
            vec![CameraFrameC::default(); (seconds * settings.fps as f64).ceil() as usize];
        assert!(plan(settings, trace, spans, &mut frames));
        frames
    }

    fn approx(value: f64, expected: f64) {
        assert!(
            (value - expected).abs() < 1e-9,
            "got {value}, expected {expected}"
        );
    }

    #[test]
    fn analytic_spring_matches_reference_and_guards_overshoot() {
        let mut spring = Spring::new(0.0);
        approx(
            spring.advance(1.0, MOTION_STEP, CAMERA),
            0.01237293489878788,
        );
        approx(spring.velocity, 1.4032247798145825);
        approx(
            spring.advance(1.0, MOTION_STEP, CAMERA),
            0.044234546148623655,
        );
        approx(spring.advance(0.045, MOTION_STEP, CAMERA), 0.045);
        assert_eq!(spring.velocity, 0.0);
        for damping in [10.0, 20.0, 21.0] {
            let mut response = Spring::new(0.0);
            for _ in 0..150 {
                response.advance(1.0, MOTION_STEP, SpringConfig { damping, ..CAMERA });
            }
            approx(response.value, 1.0);
        }
    }

    #[test]
    fn finite_profiles_match_recordly_240hz_samples() {
        approx(ease_out_zoom(0.2), 0.7521262473789156);
        approx(ease_out_zoom(0.5), 0.9717791052647867);
        let (entry, exit) = profiles();
        approx(entry.duration(), 1604.1666666666667);
        approx(exit.duration(), 1325.0);
        approx(entry.sample(250.0), 0.27847672962531944);
        approx(entry.sample(500.0), 0.6864432048977364);
        approx(exit.sample(500.0), 0.7929740933657594);
        approx(exit.sample(1000.0), 0.9909958499562832);
        for ramp in [entry, exit] {
            assert!(ramp.0.windows(2).all(|pair| pair[0] <= pair[1]));
            approx(ramp.sample(-1.0), 0.0);
            approx(ramp.sample(ramp.duration()), 1.0);
        }
    }

    #[test]
    fn anticipates_follows_and_freezes_on_release() {
        let trace = [
            sample(0.0, 0.52, 0.36, false),
            sample(1400.0, 0.218, 0.6819, true),
            sample(2650.0, 0.218, 0.6819, false),
            sample(3350.0, 0.835, 0.17, false),
            sample(3600.0, 0.8375, 0.1681, true),
            sample(5700.0, 0.8375, 0.1681, false),
            sample(6200.0, 0.06, 0.98, false),
        ];
        let frames = track(config(), &trace, &[]);
        let at = |seconds: f64| frames[(seconds * 60.0).round() as usize];
        assert_eq!(at(0.5).scale, 1.0);
        assert!(at(0.6).scale > 1.03);
        assert!((at(1.4).scale - 1.7541994).abs() < 1e-6);
        assert_eq!(at(1.4).click_age_ms, 0);
        assert_eq!(at(3.3).scale, 1.8);
        assert!(at(3.3).focus_x > at(3.0).focus_x);
        assert!(at(3.3).focus_x < at(3.6).focus_x);
        assert!(at(3.6).focus_y < 0.36);
        assert!(frames
            .windows(2)
            .filter(|pair| pair[0].scale > 1.1 && pair[1].scale > 1.1)
            .all(|pair| (pair[1].focus_x - pair[0].focus_x).abs() < 0.04));
        assert!(at(6.2).scale < at(5.7).scale);
        assert_eq!(at(6.2).focus_x, at(5.7).focus_x);
        assert_eq!(at(6.2).focus_y, at(5.7).focus_y);
        assert_eq!(at(7.0).scale, 1.0);
    }

    #[test]
    fn six_clicks_make_three_independent_sequences() {
        let times = [1400.0, 3600.0, 9400.0, 11600.0, 17400.0, 19600.0];
        let trace = times.map(|time| sample(time, 0.3, 0.7, true));
        let blocks = regions(&trace, &trace, &[], 24000.0);
        let bounds: Vec<_> = blocks
            .iter()
            .map(|block| (block.start, block.end))
            .collect();
        assert_eq!(
            bounds,
            [(500.0, 6948.0), (8295.0, 14948.0), (16295.0, 22948.0)]
        );
        let frames = track(
            CameraTrackConfig {
                end_ms: 24000.0,
                ..config()
            },
            &trace,
            &[],
        );
        assert_eq!(
            frames
                .windows(2)
                .filter(|pair| pair[0].scale == 1.0 && pair[1].scale > 1.0)
                .count(),
            3
        );
    }

    #[test]
    fn cluster_threshold_and_connected_pan_preserve_depth() {
        let clicks = [
            sample(1000.0, 0.1, 0.5, true),
            sample(3500.0, 0.9, 0.5, true),
        ];
        assert_eq!(regions(&clicks, &clicks, &[], 8000.0).len(), 1);
        let clicks = [clicks[0], sample(3850.0, 0.9, 0.5, true)];
        let blocks = regions(&clicks, &clicks, &[], 8000.0);
        assert_eq!(blocks.len(), 2);
        assert_eq!(connect(blocks, &[], 8000.0).len(), 1);
        let frames = track(config(), &clicks, &[]);
        assert!(frames
            .iter()
            .skip(135)
            .take(105)
            .all(|frame| frame.scale > 1.79));
        let first = Span {
            start: 0.0,
            end: 2500.0,
            focus: Point::CENTER,
        };
        let second = Span {
            start: 3000.0,
            end: 6000.0,
            focus: Point::CENTER,
        };
        let chain = connect(vec![first, second], &[], 8000.0);
        assert_eq!(chain.len(), 1);
        approx(chain[0].strength(2650.0), 1.0);
        let split = Span {
            start: 3001.0,
            ..second
        };
        assert_eq!(connect(vec![first, split], &[], 8000.0).len(), 2);
    }

    #[test]
    fn manual_reservation_blocks_cluster_and_hides_pointer() {
        let manual = [ManualRegionC {
            start_ms: 1300.0,
            end_ms: 1600.0,
            x: 0.35,
            y: 0.6,
        }];
        let clicks = [
            sample(1400.0, 0.2, 0.7, true),
            sample(3600.0, 0.8, 0.2, true),
        ];
        let frames = track(config(), &clicks, &manual);
        let during = frames[84]; // 1.40 s
        assert_eq!(
            (during.scale, during.focus_x, during.cursor_visible),
            (1.8, 0.35, 0)
        );
        assert_eq!(frames[120].scale, 1.0); // The entire overlapping cluster was reserved.
        let frames = track(
            CameraTrackConfig {
                auto_zoom: 0,
                ..config()
            },
            &clicks,
            &manual,
        );
        assert_eq!(frames[84].scale, 1.8);
        assert_eq!(frames[216].scale, 1.0); // 3.60 s still shows a ripple.
        assert_eq!(frames[216].click_age_ms, 0);
        assert!(frames[220].cursor_scale < 1.0);
        assert_eq!(frames[241].click_age_ms, -1);
    }

    #[test]
    fn classic_curve_and_edited_time_match_legacy_planner() {
        let settings = CameraTrackConfig {
            zoom_percent: 175,
            start_ms: 2000.0,
            speed: 2.0,
            camera_mode: 1,
            ..config()
        };
        let clicks = [
            sample(1900.0, 0.3, 0.7, true),
            sample(4020.0, 0.2, 0.3, true),
        ];
        let frames = track(settings, &clicks, &[]);
        assert_eq!(frames.len(), 180);
        let pulse = 60; // 1.01 s belongs to output frame [1, 1 + 1/60).
        assert!(frames[..pulse]
            .iter()
            .all(|frame| frame.scale == 1.0 && frame.click_age_ms == -1));
        assert_eq!(frames[pulse].click_age_ms, 0);
        assert_eq!(frames[pulse + 12].scale, 1.67);
        assert_eq!(frames[pulse + 15].scale, 1.75);
        assert_eq!(frames[pulse + 90].scale, 1.75);
        assert_eq!(frames[pulse + 105].scale, 1.0);
    }

    #[test]
    fn fixed_clock_matches_60hz_at_shared_timestamps_and_clamps_coordinates() {
        let trace = [
            sample(0.0, -0.5, 1.5, false),
            sample(1800.0, 1.2, 0.3, true),
        ];
        let reference = track(config(), &trace, &[]);
        let other = track(
            CameraTrackConfig {
                fps: 24,
                ..config()
            },
            &trace,
            &[],
        );
        for (i, frame) in other.iter().enumerate() {
            if i % 2 == 0 {
                let matched = reference[i * 5 / 2];
                assert!((frame.scale - matched.scale).abs() < 1e-6);
                assert!((frame.focus_x - matched.focus_x).abs() < 1e-6);
            }
            for coordinate in [frame.focus_x, frame.focus_y, frame.cursor_x, frame.cursor_y] {
                assert!((0.0..=1.0).contains(&coordinate));
            }
        }
    }

    #[test]
    fn abi_rejects_null_or_invalid_input_without_touching_output() {
        use std::ptr::{null, null_mut};
        let mut settings = config();
        let mut frame = CameraFrameC::default();
        unsafe {
            assert_eq!(
                crate::plan_camera_track(&settings, null(), 1, null(), 0, &mut frame, 1),
                0
            );
            assert_eq!(
                crate::plan_camera_track(&settings, null(), 0, null(), 0, null_mut(), 1),
                0
            );
            assert_eq!(
                crate::plan_camera_track(&settings, null(), 0, null(), 0, &mut frame, 1),
                1
            );
        }
        assert_eq!(frame.cursor_visible, 0);
        settings.fps = 0;
        assert!(!plan(settings, &[], &[], std::slice::from_mut(&mut frame)));
        assert_eq!(frame.scale, 1.0);
        let bad = [sample(f64::NAN, 0.1, 0.1, true)];
        assert!(!plan(config(), &bad, &[], std::slice::from_mut(&mut frame)));
        let overflow = [sample(1e308, 0.5, 0.5, true)];
        let slow = CameraTrackConfig {
            speed: 0.25,
            ..config()
        };
        assert!(!plan(slow, &overflow, &[], std::slice::from_mut(&mut frame)));
    }
}
