# List scene names, or debug one in a real window with verbose engine output:
#   make debug-scene                        list scene names
#   make debug-scene scene=level_root       run scenes/level_root.tscn
GODOT ?= godot

.PHONY: debug-scene

debug-scene:
ifdef scene
	$(GODOT) --verbose --path "$(CURDIR)" "res://scenes/$(scene).tscn"
else
	@find scenes -name '*.tscn' -exec basename {} .tscn \; | sort
endif
