extends Node

func _ready() -> void:
	var w = preload("res://tests/net_client.gd").new()
	w.name = "NetClientWatcher"
	get_tree().root.add_child.call_deferred(w)
