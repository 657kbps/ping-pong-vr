@tool
extends Node3D

# The hall GLB is rendered exclusively from the Cycles baked radiance atlas.
# There is no LightmapGI fallback: missing Cycles assets are a build error.


func _ready() -> void:
	var applied := preload("res://scripts/cycles_room_material.gd").apply_meshes(
			self, "res://assets/lightmaps/cycles_hall_agx.png")
	if not applied:
		push_error("Cycles hall atlas missing or invalid: res://assets/lightmaps/cycles_hall_agx.png")
