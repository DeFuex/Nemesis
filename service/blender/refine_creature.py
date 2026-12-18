"""Import a Meshy GLB, stand it on the ground, and save .blend plus .glb."""
import os
import sys

import bpy

TARGET_HEIGHT = 1.6
HEIGHT_EPSILON = 0.001
USAGE = (
    "usage: Blender --background --python refine_creature.py -- "
    "source.glb out.blend out.glb [sprites.png preview.png]"
)


def fail(message):
    text = "refine_creature: " + message
    print(text, file=sys.stderr)
    sys.stderr.flush()
    raise SystemExit(1)


def parse_args():
    if "--" not in sys.argv:
        fail(USAGE)
    args = sys.argv[sys.argv.index("--") + 1 :]
    if len(args) not in (3, 5):
        fail(USAGE + " (got %d argument(s))" % len(args))
    source, blend_path, glb_path = (os.path.abspath(path) for path in args[:3])
    sprites_path = os.path.abspath(args[3]) if len(args) == 5 else ""
    preview_path = os.path.abspath(args[4]) if len(args) == 5 else ""
    if not os.path.isfile(source):
        fail("source file is missing: " + source)
    return source, blend_path, glb_path, sprites_path, preview_path


def mesh_objects():
    meshes = []
    for obj in bpy.context.scene.objects:
        if obj.type != "MESH" or obj.data is None:
            continue
        if len(obj.data.vertices) == 0:
            continue
        meshes.append(obj)
    return meshes


def world_z_extents(meshes):
    depsgraph = bpy.context.evaluated_depsgraph_get()
    lowest = None
    highest = None
    for obj in meshes:
        evaluated = obj.evaluated_get(depsgraph)
        mesh = evaluated.to_mesh()
        try:
            if mesh is None:
                continue
            matrix = evaluated.matrix_world
            for vertex in mesh.vertices:
                z = (matrix @ vertex.co).z
                lowest = z if lowest is None else min(lowest, z)
                highest = z if highest is None else max(highest, z)
        finally:
            evaluated.to_mesh_clear()
    if lowest is None or highest is None:
        fail("imported meshes have no vertices")
    return lowest, highest


def ensure_object_mode():
    active = bpy.context.view_layer.objects.active
    if active is not None and active.mode != "OBJECT":
        bpy.ops.object.mode_set(mode="OBJECT")


def make_selectable(obj):
    obj.hide_set(False)
    obj.hide_viewport = False
    obj.hide_select = False


def select_only(objects):
    bpy.ops.object.select_all(action="DESELECT")
    for obj in objects:
        make_selectable(obj)
        obj.select_set(True)
    if objects:
        bpy.context.view_layer.objects.active = objects[0]


def apply_object_transforms(objects):
    ensure_object_mode()
    for obj in objects:
        if obj.type not in {"MESH", "ARMATURE", "EMPTY", "CURVE", "FONT", "SURFACE", "META"}:
            continue
        select_only([obj])
        bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)


def parent_roots_to(root):
    for obj in list(bpy.context.scene.objects):
        if obj == root or obj.parent is not None:
            continue
        world = obj.matrix_world.copy()
        obj.parent = root
        obj.matrix_world = world


def unparent_keep_world(root):
    children = [obj for obj in bpy.context.scene.objects if obj != root]
    if children:
        select_only(children)
        bpy.ops.object.parent_clear(type="CLEAR_KEEP_TRANSFORM")
    bpy.data.objects.remove(root, do_unlink=True)


def ensure_parent_dir(path):
    directory = os.path.dirname(path)
    if directory:
        os.makedirs(directory, exist_ok=True)


def import_source(source):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    try:
        result = bpy.ops.import_scene.gltf(filepath=source)
    except Exception as exc:
        fail("failed to import %s: %s" % (source, exc))
    if "FINISHED" not in result:
        fail("failed to import " + source)
    meshes = mesh_objects()
    if not meshes:
        fail("import produced no mesh: " + source)
    return meshes


def stand_on_ground(meshes):
    lowest, highest = world_z_extents(meshes)
    height = highest - lowest
    if height < HEIGHT_EPSILON:
        fail("creature mesh has no measurable height")

    root = bpy.data.objects.new("NemesisCreature", None)
    bpy.context.scene.collection.objects.link(root)
    parent_roots_to(root)

    root.location.z -= lowest
    bpy.context.view_layer.update()
    root.scale = (TARGET_HEIGHT / height,) * 3
    bpy.context.view_layer.update()

    unparent_keep_world(root)
    apply_object_transforms(list(bpy.context.scene.objects))
    bpy.context.view_layer.update()

    meshes = mesh_objects()
    if not meshes:
        fail("mesh was lost while applying transforms")

    lowest, highest = world_z_extents(meshes)
    if abs(lowest) > HEIGHT_EPSILON:
        for obj in bpy.context.scene.objects:
            if obj.parent is None:
                obj.location.z -= lowest
        apply_object_transforms(list(bpy.context.scene.objects))
        bpy.context.view_layer.update()
        lowest, highest = world_z_extents(mesh_objects())

    height = highest - lowest
    if abs(height - TARGET_HEIGHT) > 0.01:
        fail("creature height is %.4f m after scale, expected %.1f m" % (height, TARGET_HEIGHT))
    if abs(lowest) > 0.01:
        fail("creature is not standing on z=0 (lowest z=%.4f)" % lowest)
    return height, lowest


def export_outputs(blend_path, glb_path):
    ensure_parent_dir(blend_path)
    ensure_parent_dir(glb_path)
    try:
        bpy.ops.wm.save_as_mainfile(filepath=blend_path)
    except Exception as exc:
        fail("failed to save blend %s: %s" % (blend_path, exc))
    if not os.path.isfile(blend_path):
        fail("blend file was not written: " + blend_path)

    try:
        result = bpy.ops.export_scene.gltf(
            filepath=glb_path,
            export_format="GLB",
            export_yup=True,
            export_apply=True,
            export_texcoords=True,
            export_normals=True,
            export_materials="EXPORT",
            export_cameras=False,
            export_lights=False,
            export_draco_mesh_compression_enable=False,
        )
    except Exception as exc:
        fail("failed to export glb %s: %s" % (glb_path, exc))
    if "FINISHED" not in result:
        fail("failed to export glb " + glb_path)
    if not os.path.isfile(glb_path) or os.path.getsize(glb_path) == 0:
        fail("glb file was not written: " + glb_path)


def _look_at(camera, target):
    direction = target - camera.location
    camera.rotation_euler = direction.to_track_quat("-Z", "Y").to_euler()


def _setup_capture_scene():
    scene = bpy.context.scene
    scene.render.engine = "BLENDER_WORKBENCH"
    scene.render.film_transparent = True
    scene.render.resolution_x = 256
    scene.render.resolution_y = 256
    scene.render.resolution_percentage = 100
    scene.render.image_settings.file_format = "PNG"
    scene.render.image_settings.color_mode = "RGBA"
    shading = scene.display.shading
    shading.light = "STUDIO"
    shading.color_type = "TEXTURE"
    camera_data = bpy.data.cameras.new("NemesisCapture")
    camera = bpy.data.objects.new("NemesisCapture", camera_data)
    scene.collection.objects.link(camera)
    scene.camera = camera
    camera_data.lens = 50
    return camera


def _render_png(path):
    ensure_parent_dir(path)
    bpy.context.scene.render.filepath = path
    bpy.ops.render.render(write_still=True)
    if not os.path.isfile(path) or os.path.getsize(path) == 0:
        fail("render was not written: " + path)


def bake_sprites_and_preview(sprites_path, preview_path):
    if not sprites_path and not preview_path:
        return
    camera = _setup_capture_scene()
    target = bpy.context.scene.cursor.location.copy()
    target.x = 0.0
    target.y = 0.0
    target.z = 0.85
    frame_paths = []
    views = []
    for index in range(8):
        views.append(("top_%02d" % index, index * 45.0, 28.0, 3.4))
    views.append(("front", 180.0, 8.0, 3.6))
    sprite_dir = os.path.dirname(sprites_path) if sprites_path else os.path.dirname(preview_path)
    os.makedirs(sprite_dir, exist_ok=True)
    for name, yaw_deg, pitch_deg, distance in views:
        yaw = yaw_deg * 3.141592653589793 / 180.0
        pitch = pitch_deg * 3.141592653589793 / 180.0
        camera.location.x = distance * math_sin(yaw) * math_cos(pitch)
        camera.location.y = -distance * math_cos(yaw) * math_cos(pitch)
        camera.location.z = target.z + distance * math_sin(pitch)
        _look_at(camera, target)
        frame_path = os.path.join(sprite_dir, name + ".png")
        _render_png(frame_path)
        frame_paths.append(frame_path)
        print("refine_creature: rendered sprite part " + frame_path)
    if preview_path:
        camera.location = (2.4, -2.8, 1.7)
        _look_at(camera, target)
        bpy.context.scene.render.resolution_x = 512
        bpy.context.scene.render.resolution_y = 512
        _render_png(preview_path)
        print("refine_creature: wrote preview " + preview_path)
    if sprites_path:
        _pack_sheet(frame_paths, sprites_path)
        print("refine_creature: wrote sprite sheet " + sprites_path)


def math_sin(value):
    import math
    return math.sin(value)


def math_cos(value):
    import math
    return math.cos(value)


def _pack_sheet(frame_paths, sprites_path):
    images = []
    for path in frame_paths:
        image = bpy.data.images.load(path)
        images.append(image)
    width = 256
    height = 256
    columns = 3
    rows = 3
    sheet = bpy.data.images.new("NemesisSpriteSheet", width=width * columns, height=height * rows, alpha=True)
    pixels = [0.0] * (width * columns * height * rows * 4)
    for index, image in enumerate(images):
        image.scale(width, height)
        src = list(image.pixels)
        column = index % columns
        row = index // columns
        for y in range(height):
            for x in range(width):
                src_i = (y * width + x) * 4
                dst_x = column * width + x
                dst_y = (rows - 1 - row) * height + y
                dst_i = (dst_y * width * columns + dst_x) * 4
                pixels[dst_i:dst_i + 4] = src[src_i:src_i + 4]
    sheet.pixels = pixels
    ensure_parent_dir(sprites_path)
    sheet.filepath_raw = sprites_path
    sheet.file_format = "PNG"
    sheet.save()
    if not os.path.isfile(sprites_path) or os.path.getsize(sprites_path) == 0:
        fail("sprite sheet was not written: " + sprites_path)


def main():
    source, blend_path, glb_path, sprites_path, preview_path = parse_args()
    meshes = import_source(source)
    height, lowest = stand_on_ground(meshes)
    export_outputs(blend_path, glb_path)
    bake_sprites_and_preview(sprites_path, preview_path)
    print(
        "refine_creature: wrote %s and %s (height=%.3f m, lowest z=%.4f)"
        % (blend_path, glb_path, height, lowest)
    )


if __name__ == "__main__":
    try:
        main()
    except SystemExit:
        raise
    except Exception as exc:
        fail("refine failed: %s" % exc)
