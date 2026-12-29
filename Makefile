.DEFAULT_GOAL := help

SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c

ENV := bash tools/env.sh
DEMO_PROJECT := examples/demo/project.json
DEMO_OUT_DIR := .build/demo
ifeq ($(shell uname -s),Darwin)
NATIVE_ENGINE := engine-metal
NATIVE_TESTS := test-native
endif

.PHONY: engine-metal test-native help setup engines engine-blood engine-rust app test test-engines test-timeline test-studio quick bench fixture demo clean distclean

help:
	@echo "双镜（Blood / Rust 双引擎项目）构建与演示指令"
	@echo ""
	@echo "常用目标："
	@echo "  make setup      检测 PATH 匹配工具或安装隔离工具链到 .build/tools/（Blood 0.0.26、Rust 1.101.0 minimal），并检测 FFmpeg"
	@echo "  make engines    编译 Blood、Rust 动态库和 macOS 硬件导出器"
	@echo "  make app        在双引擎就绪后构建 macOS 原生应用 -> .build/双镜.app"
	@echo "  make test       运行引擎、时间轴和导出测试，macOS 同时运行应用自检与硬件导出测试"
	@echo "  make quick      运行快速基准测试（python3 bench/run.py --quick）"
	@echo "  make bench      运行完整基准测试（python3 bench/run.py）"
	@echo "  make fixture    离线生成模拟桌面教程素材 -> examples/demo/{screen.mp4,webcam.mov,trace.csv}"
	@echo "  make demo       使用双引擎导出演示片与对照预览帧 -> .build/demo/{demo_blood.mp4,demo_rust.mp4,preview_blood.png,preview_rust.png}"
	@echo "  make clean      清理构建与演示产物（保留 .build/tools/ 隔离工具链）"
	@echo "  make distclean  同时清理 .build/tools/ 隔离工具链"

setup:
	@bash tools/setup.sh

engine-blood:
	@$(ENV) --require-blood -- bash blood/build.sh
	@test -f .build/blood.dylib || (echo "[错误] blood/build.sh 未生成 .build/blood.dylib" >&2; exit 1)

engine-rust:
	@$(ENV) --require-rust -- bash rust/build.sh
	@test -f .build/rust.dylib || (echo "[错误] rust/build.sh 未生成 .build/rust.dylib" >&2; exit 1)

engine-metal: engine-rust
	@$(ENV) --require-swift -- bash mac/build.sh exporter

engines: engine-blood engine-rust $(NATIVE_ENGINE)
	@echo "[引擎] 已生成：.build/blood.dylib 与 .build/rust.dylib"

app: engines
	@DUOJING_EXPORTER_BUILT=1 $(ENV) --require-swift -- bash mac/build.sh
	@test -d .build/双镜.app || (echo "[错误] mac/build.sh 未生成 .build/双镜.app" >&2; exit 1)
	@echo "[应用] 已生成：.build/双镜.app"

test-engines: engines
	@$(ENV) --require-blood -- bash blood/build.sh test
	@$(ENV) --require-rust -- bash rust/build.sh test

test-timeline: engines fixture
	@$(ENV) -- python3 timeline/test_plan.py

test-studio: engines fixture
	@$(ENV) --require-ffmpeg -- python3 scripts/test_studio.py

test-native: engines fixture
	@$(ENV) --require-swift -- bash mac/build.sh test
	@$(ENV) --require-ffmpeg -- python3 scripts/test_native.py

test: test-engines test-timeline test-studio $(NATIVE_TESTS)
	@echo "[测试] 全部引擎单测、时间轴测试与 studio 测试通过。"

quick: engines
	@$(ENV) -- python3 bench/run.py --quick

bench: engines
	@$(ENV) -- python3 bench/run.py

fixture:
	@bash tools/generate_demo.sh

demo: engines fixture
	@mkdir -p "$(DEMO_OUT_DIR)"
	@$(ENV) --require-ffmpeg -- python3 scripts/studio.py preview "$(DEMO_PROJECT)" "$(DEMO_OUT_DIR)/preview_blood.png" --engine blood --time 1.65
	@$(ENV) --require-ffmpeg -- python3 scripts/studio.py preview "$(DEMO_PROJECT)" "$(DEMO_OUT_DIR)/preview_rust.png" --engine rust --time 1.65
	@$(ENV) --require-ffmpeg -- python3 scripts/studio.py export "$(DEMO_PROJECT)" "$(DEMO_OUT_DIR)/demo_blood.mp4" --engine blood
	@$(ENV) --require-ffmpeg -- python3 scripts/studio.py export "$(DEMO_PROJECT)" "$(DEMO_OUT_DIR)/demo_rust.mp4" --engine rust
	@echo "[演示] 已输出到 $(DEMO_OUT_DIR)/："
	@echo "       - $(DEMO_OUT_DIR)/demo_blood.mp4"
	@echo "       - $(DEMO_OUT_DIR)/demo_rust.mp4"
	@echo "       - $(DEMO_OUT_DIR)/preview_blood.png"
	@echo "       - $(DEMO_OUT_DIR)/preview_rust.png"

clean:
	@rm -rf .build/duojing-export .build/Compose.metal .build/blood.dylib .build/rust.dylib .build/person_mask.dylib .build/双镜.app .build/metal-rec.app "$(DEMO_OUT_DIR)" .build/tools-gen .build/tools-setup.* .build/tools-selftest*
	@rm -f examples/demo/screen.mp4 examples/demo/webcam.mov
	@echo "[清理] 已清理构建产物与离线演示视频（保留 .build/tools/）。"

distclean: clean
	@rm -rf .build/tools
	@echo "[清理] 已移除 .build/tools/ 隔离工具链。"
