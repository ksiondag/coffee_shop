extends RefCounted

# AI-SLOP PROTOTYPE: liquid level in a container of revolution, any orientation.
#
# Values are in the container's model space. Inner radius:
#   profile_radius(y) = r * sqrt(1 - (1 - t)^2 * taper), t = 0 at floor, 1 at rim
# (a cylinder when taper = 0, a bowl when taper > 0). Same profile as the 3D
# fluid grid and the shaders.
#
# The inside is filled with sample points, each standing for an equal volume.
# The liquid surface is the plane dot(n, p) = d, with n = world-up in local
# space. Liquid sits where dot(n, p) < d, so for a volume V the plane goes
# through the k-th lowest sample along n, with k = V / cell_volume. Sorting the
# projected samples is native and fast, and works even upside down.

var radius: float
var floor_y: float
var rim_y: float
var taper: float

var _points := PackedVector3Array()
var _cell_volume := 0.0
var _sorted := PackedFloat32Array()
var _rim := PackedVector3Array()


func _init(r: float, floor_level: float, rim_level: float, bowl_taper: float, samples: int = 2500) -> void:
	radius = r
	floor_y = floor_level
	rim_y = rim_level
	taper = bowl_taper
	var box := 4.0 * r * r * (rim_y - floor_y)
	var h := pow(box / samples, 1.0 / 3.0)
	_cell_volume = h * h * h
	var y := floor_y + h * 0.5
	while y < rim_y:
		var x := -r + h * 0.5
		while x < r:
			var z := -r + h * 0.5
			while z < r:
				if Vector2(x, z).length() < profile_radius(y):
					_points.append(Vector3(x, y, z))
				z += h
			x += h
		y += h
	for i in 32:
		var a := TAU * i / 32.0
		_rim.append(Vector3(cos(a) * r, rim_y, sin(a) * r))


func profile_radius(y: float) -> float:
	var t := clampf((y - floor_y) / (rim_y - floor_y), 0.0, 1.0)
	return radius * sqrt(maxf(1.0 - (1.0 - t) * (1.0 - t) * taper, 0.0))


func is_inside(p: Vector3) -> bool:
	if p.y < floor_y or p.y > rim_y:
		return false
	return Vector2(p.x, p.z).length() < profile_radius(p.y)


func total_volume() -> float:
	return _points.size() * _cell_volume


# Project every sample onto n. Call once per frame before the queries below.
func orient(n: Vector3) -> void:
	_sorted.resize(_points.size())
	for i in _points.size():
		_sorted[i] = n.dot(_points[i])
	_sorted.sort()


# Lowest point of the rim along n: liquid spills once the plane passes it
func rim_d(n: Vector3) -> float:
	var lowest := INF
	for p in _rim:
		lowest = minf(lowest, n.dot(p))
	return lowest


func lowest_rim_point(n: Vector3) -> Vector3:
	var best := _rim[0]
	for p in _rim:
		if n.dot(p) < n.dot(best):
			best = p
	return best


# Volume below the plane offset d (needs orient)
func volume_below(d: float) -> float:
	return _sorted.bsearch(d) * _cell_volume


# Plane offset holding the given volume (needs orient)
func solve_d(volume: float) -> float:
	var n := _sorted.size()
	if n == 0:
		return 0.0
	var k := volume / _cell_volume
	if k <= 0.0:
		return _sorted[0] - 1e-4
	if k >= n - 1:
		return _sorted[n - 1]
	var i := int(k)
	return lerpf(_sorted[i], _sorted[i + 1], k - i)
