extends Node

func _ready() -> void:
	var w = preload("res://tests/shot.gd").new()
	w.name = "ShotWatcher"
	get_tree().root.add_child.call_deferred(w)
