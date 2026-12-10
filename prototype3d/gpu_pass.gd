extends RefCounted

# AI-SLOP PROTOTYPE: minimal compute pass helper. All images go in set 0 at
# bindings 0..n in the order given. Must be created and used on the render thread.

var rd: RenderingDevice
var shader: RID
var pipeline: RID
var local_size: Vector3i


func _init(path: String, local: Vector3i) -> void:
	local_size = local
	rd = RenderingServer.get_rendering_device()
	var file: RDShaderFile = load(path)
	var spirv := file.get_spirv()
	if spirv.compile_error_compute != "":
		push_error("%s failed to compile:\n%s" % [path, spirv.compile_error_compute])
		return
	shader = rd.shader_create_from_spirv(spirv)
	pipeline = rd.compute_pipeline_create(shader)


# push is padded to 16 bytes; shaders declare their push blocks in vec4 multiples
func dispatch(images: Array, push: PackedFloat32Array, size: Vector3i) -> void:
	if not pipeline.is_valid():
		return
	var uniforms: Array[RDUniform] = []
	for i in images.size():
		var u := RDUniform.new()
		u.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		u.binding = i
		u.add_id(images[i])
		uniforms.append(u)
	var uniform_set := UniformSetCacheRD.get_cache(shader, 0, uniforms)
	while push.size() % 4 != 0:
		push.append(0.0)
	var bytes := push.to_byte_array()

	var cl := rd.compute_list_begin()
	rd.compute_list_bind_compute_pipeline(cl, pipeline)
	rd.compute_list_bind_uniform_set(cl, uniform_set, 0)
	rd.compute_list_set_push_constant(cl, bytes, bytes.size())
	rd.compute_list_dispatch(
		cl,
		(size.x - 1) / local_size.x + 1,
		(size.y - 1) / local_size.y + 1,
		(size.z - 1) / local_size.z + 1,
	)
	rd.compute_list_end()


func release() -> void:
	if shader.is_valid():
		rd.free_rid(shader)
	shader = RID()
	pipeline = RID()
