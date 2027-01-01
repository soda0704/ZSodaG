@tool
extends FogVolume

func _ready() -> void:
	# Preloading this shader compiles it even on renderers without volume fog.
	if RenderingServer.get_current_rendering_method() != "forward_plus":
		visible = false
		return
	var mist := ShaderMaterial.new()
	mist.shader = load("res://assets/environments/snow/ground_mist.gdshader")
	mist.set_shader_parameter("density", 0.004)
	material = mist
