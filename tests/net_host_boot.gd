extends Node

func _ready() -> void:
	var w = preload("res://tests/net_host.gd").new()
	w.name = "NetHostWatcher"
	get_tree().root.add_child.call_deferred(w)
