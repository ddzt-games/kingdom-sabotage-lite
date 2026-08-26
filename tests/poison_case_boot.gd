extends Node
## PoisonCase.tscn root. Parks the watcher under /root so it survives the
## change_scene_to_file into the match.

func _ready() -> void:
	var watcher = preload("res://tests/poison_case.gd").new()
	watcher.name = "TestWatcher"
	get_tree().root.add_child.call_deferred(watcher)
