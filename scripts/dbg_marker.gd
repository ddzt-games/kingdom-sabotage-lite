extends Node
## Child of Dbg. Runs FIRST every frame (process_priority pushed to the floor)
## so Dbg knows the moment the engine hands control back to scripts. Dbg itself
## runs LAST, closing the loop: anything between Dbg's end-of-frame beat and
## this node's next beat is engine time (render, swap, vsync, OS).

func _process(_d: float) -> void:
	Dbg._frame_begin()

func _physics_process(_d: float) -> void:
	Dbg._phys_begin()
