extends Node
## Sim.tscn root. Parks the real watcher directly under /root so it survives
## the change_scene_to_file into the match.

func _ready() -> void:
	var watcher = preload("res://tests/sim.gd").new()
	watcher.name = "SimWatcher"
	get_tree().root.add_child.call_deferred(watcher)
