extends Resource

# AI-SLOP PROTOTYPE: recorded pour session.
# One row per frame: dt, mug transform, jug transform, head/camera transform.
# Transforms are 12 floats: basis x, y, z columns, then origin.
# Playback drives the mug and jug transforms directly. Volumes, flow and both
# sims are re-simulated, so the same motion can be replayed against new
# parameters.

const XFORM_SIZE := 12
const ROW_SIZE := 1 + 3 * XFORM_SIZE
enum Slot { MUG, JUG, HEAD }

@export var created := ""
@export var vr := false
@export var jug_start_ml := 300.0
@export var cup_start_ml := 60.0
@export var rows := PackedFloat32Array()


func row_count() -> int:
	@warning_ignore("integer_division")
	return rows.size() / ROW_SIZE


func duration() -> float:
	var t := 0.0
	for i in row_count():
		t += get_dt(i)
	return t


func get_dt(row: int) -> float:
	return rows[row * ROW_SIZE]


func get_xform(row: int, slot: int) -> Transform3D:
	var o := row * ROW_SIZE + 1 + slot * XFORM_SIZE
	var r := rows
	return Transform3D(
		Vector3(r[o], r[o + 1], r[o + 2]),
		Vector3(r[o + 3], r[o + 4], r[o + 5]),
		Vector3(r[o + 6], r[o + 7], r[o + 8]),
		Vector3(r[o + 9], r[o + 10], r[o + 11]),
	)


func add_row(dt: float, mug: Transform3D, jug: Transform3D, head: Transform3D) -> void:
	rows.append(dt)
	for t in [mug, jug, head]:
		var x: Transform3D = t
		rows.append_array([
			x.basis.x.x, x.basis.x.y, x.basis.x.z,
			x.basis.y.x, x.basis.y.y, x.basis.y.z,
			x.basis.z.x, x.basis.z.y, x.basis.z.z,
			x.origin.x, x.origin.y, x.origin.z,
		])
