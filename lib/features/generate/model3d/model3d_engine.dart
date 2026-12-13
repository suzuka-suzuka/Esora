// 3D 图层的渲染：用 flutter_scene（Flutter GPU）画，flutter_vrm 读 VRM。
// VRM 0.x 和 PMX 先在内存里改写成 VRM 1.0，统一走 flutter_vrm（卡通着色、描边、透明）。
// 画布只通过 [Model3DEngine] 用它；测试里换成不碰显卡的假实现。
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart' hide Material;
import 'package:flutter_vrm/flutter_vrm.dart';
import 'package:vector_math/vector_math.dart';

import 'model3d_state.dart';
import 'pmx.dart';
import 'pmx_texture.dart';
import 'vrm0.dart';

/// 姿势工具能选的一根骨骼。
class Bone3D {
  const Bone3D({required this.key, required this.position, this.parentKey});

  /// 存姿势用的名字（VRM 是人形骨骼名，glTF 是「序号:关节名」）。
  final String key;

  /// 现在的位置（世界坐标）。
  final Vector3 position;
  final String? parentKey;

  /// 显示用的名字。
  String get label => boneLabel(key);
}

/// 改骨骼姿势要用到的矩阵。
class BoneFrame {
  const BoneFrame({required this.parentGlobal, required this.restLocal, required this.global});

  final Matrix4 parentGlobal;
  final Matrix4 restLocal;
  final Matrix4 global;
}

/// 读模型的结果：成功时可能带一句提示（比如缺了几张贴图）。
class Model3DLoadResult {
  const Model3DLoadResult({this.warning});

  final String? warning;
}

/// 一个 3D 图层用的场景。
abstract class Model3DEngine {
  /// 准备显卡资源；用不了时抛异常。
  Future<void> init();

  /// 读入一个模型（之后 [sync] 摆位置和姿势）。读不出来时抛异常。
  Future<Model3DLoadResult> load(Model3DItem item);

  bool has(String modelId);

  /// 按 [state] 摆相机、模型和骨骼。[state] 里没有的模型会被拿掉。
  void sync(Model3DLayer state);

  /// 在 (0, 0, size) 里画出现在的样子（实时编辑用），[pixelRatio] 是渲染精度。
  void paint(ui.Canvas canvas, ui.Size size, double pixelRatio);

  /// 按画布大小渲染成透明背景的图（存进图层）。
  ui.Image renderImage(int width, int height);

  /// 世界坐标换成画布里的坐标（[size] 是画布大小）；在相机后面返回 null。
  ui.Offset? project(Vector3 world, ui.Size size);

  /// 画布上一点对应的射线。
  Ray rayAt(ui.Offset point, ui.Size size);

  List<Bone3D> bones(String modelId);

  BoneFrame? boneFrame(String modelId, String boneKey);

  /// 点到的模型（最近的那个）。
  String? pickModel(ui.Offset point, ui.Size size);

  /// 模型现在大概占的盒子（自动取景用）。
  ({Vector3 min, Vector3 max})? bounds(String modelId);

  void dispose();
}

class _Bone {
  _Bone(this.key, this.node, this.rest, this.parentKey);

  final String key;
  final Node node;
  final Matrix4 rest;
  final String? parentKey;
}

/// PMX 的全部骨骼（摆姿势只显示一部分，但付与、复位要全算）。
class _PmxRig {
  _PmxRig(this.nodes, this.rest, this.info);

  final List<Node?> nodes;
  final List<Matrix4> rest;
  final List<PmxBoneInfo> info;
}

class _Loaded {
  _Loaded(this.holder, this.model, this.avatar, this.bones, {this.pmx, this.humanoidHit = true});

  final Node holder;
  final Node model;
  final VrmAvatar? avatar;
  final List<_Bone> bones;
  final _PmxRig? pmx;

  /// 能用 VRM 人形骨骼的碰撞体点选（PMX 没找全标准骨骼时不行）。
  final bool humanoidHit;
  late final Map<String, _Bone> byKey = {for (final b in bones) b.key: b};
}

/// 贴图最长边限制（PMX 常见 4096 的图，全尺寸太占显存，画布也用不上）。
const _maxTextureSize = 2048;

Future<VrmAvatar> _loadAvatar(Uint8List bytes) async {
  final glb = GlbContainer.parse(bytes);
  final document = VrmDocument.fromGltfJson(glb.json);
  final imported = await Node.fromGlbBytes(
    bytes,
    maxTextureSize: _maxTextureSize,
    onWarning: (_) {},
  );
  return VrmAvatar.fromImported(document, imported, binary: glb.binary);
}

/// flutter_scene 的实现。
class SceneModel3DEngine implements Model3DEngine {
  // Scene 构造时就会访问 GPU。在 init 的异步错误处理范围内创建它。
  late final Scene _scene;
  final _camera = PerspectiveCamera(fovRadiansY: 30 * degrees2Radians, fovNear: 0.02, fovFar: 500);
  final _loaded = <String, _Loaded>{};
  int _version = 0;
  ui.Image? _frame;
  (int, ui.Size, double)? _frameKey;

  @override
  Future<void> init() async {
    _scene = Scene();
    await Scene.initializeStaticResources();
    _scene.antiAliasingMode = AntiAliasingMode.msaa;
    // 默认 GPU 还没画完上一帧时会重复上一张图（给连续动画用的节流）。
    // 我们只在改动后画一次，提交的图必须是当下的样子，所以每次都真画。
    _scene.maxGpuFramesInFlight = 0;
    // 从镜头这边斜上方照过来（模型默认面朝 -Z，相机在 -Z 那边）。
    _scene.directionalLight = DirectionalLight(
      direction: Vector3(0.3, -0.5, 1)..normalize(),
      intensity: 3,
    );
  }

  @override
  bool has(String modelId) => _loaded.containsKey(modelId);

  @override
  Future<Model3DLoadResult> load(Model3DItem item) async {
    final src = item.source;
    String? warning;
    VrmAvatar? avatar;
    Node model;
    PmxConversion? pmx;
    switch (src.format) {
      case Model3DFormat.vrm:
        try {
          avatar = await _loadAvatar(src.bytes);
          model = avatar.root;
        } on FormatException {
          // flutter_vrm 只认 VRM 1.0；0.x 先改写成 1.0，还不行就按普通 glTF 读。
          final converted = convertVrm0(src.bytes);
          try {
            if (converted == null) throw const FormatException();
            avatar = await _loadAvatar(converted);
            model = avatar.root;
          } on FormatException {
            model = await Node.fromGlbBytes(src.bytes, maxTextureSize: _maxTextureSize);
            warning = '「${src.name}」的人形骨骼不全，按普通模型载入（没有卡通着色）';
          }
        }
      case Model3DFormat.pmx:
        final (conversion, missing) = await _convertPmx(src);
        pmx = conversion;
        avatar = await _loadAvatar(conversion.glb);
        model = avatar.root;
        if (missing.isNotEmpty) {
          final shown = missing.take(3).join('、');
          warning =
              '「${src.name}」缺 ${missing.length} 张贴图：$shown${missing.length > 3 ? ' 等' : ''}'
              '（拖入 .pmx 时要和贴图放在原来的文件夹里，或者整个文件夹打成 zip）';
        }
      case Model3DFormat.glb:
        model = await Node.fromGlbBytes(src.bytes, maxTextureSize: _maxTextureSize);
      case Model3DFormat.gltf:
        model = await Node.fromGltfBytes(
          src.bytes,
          resolveUri: (uri) async {
            final key = Uri.decodeFull(uri).replaceAll('\\', '/');
            final hit =
                src.resources[key] ??
                src.resources.entries
                    .where((e) => e.key.endsWith('/$key') || key.endsWith('/${e.key}'))
                    .firstOrNull
                    ?.value;
            if (hit == null) throw StateError('缺少文件 $uri（带外部文件的 glTF 请打成 zip 导入）');
            return hit;
          },
          maxTextureSize: _maxTextureSize,
        );
    }
    if (avatar != null) {
      avatar.autoBlink.enabled = false;
      avatar.lookAt.enabled = false;
      // 摆姿势用，头发衣服不做物理，结果每次都一样。
      avatar.springBones.enabled = false;
    }
    final holder = Node(name: 'model:${item.id}')..add(model);
    _PmxRig? rig;
    List<_Bone> bones;
    if (pmx != null && avatar != null) {
      rig = _PmxRig(
        [for (var i = 0; i < pmx.bones.length; i++) avatar.gltfNodes[i]],
        [
          for (var i = 0; i < pmx.bones.length; i++)
            avatar.gltfNodes[i]?.localTransform.clone() ?? Matrix4.identity(),
        ],
        pmx.bones,
      );
      bones = _pmxBones(rig);
    } else {
      bones = avatar != null ? _vrmBones(avatar) : _jointBones(model);
    }
    _scene.add(holder);
    _loaded[item.id] = _Loaded(
      holder,
      model,
      avatar,
      bones,
      pmx: rig,
      humanoidHit: pmx?.humanoidComplete ?? true,
    );
    _version++;
    return Model3DLoadResult(warning: warning);
  }

  /// 读 PMX 和它的贴图，转成 VRM 1.0 的 glb。返回缺的（或格式不支持的）贴图。
  static Future<(PmxConversion, List<String>)> _convertPmx(Model3DSource src) async {
    final model = parsePmx(src.bytes);
    final used = model.usedTextures, toons = model.toonTextures;
    final textures = List<PmxTexture?>.filled(model.textures.length, null);
    final missing = <String>[];
    for (final (i, path) in model.textures.indexed) {
      if (!used.contains(i)) continue;
      final bytes = src.resources[normalizeResourcePath(path)];
      final prepared = bytes == null
          ? null
          : await preparePmxTexture(bytes, path, toon: toons.contains(i));
      if (prepared == null) {
        missing.add(path.replaceAll('\\', '/').split('/').last);
      }
      textures[i] = prepared;
    }
    return (buildPmxGlb(model, textures), missing);
  }

  /// PMX：只列出能摆的骨骼，父骨骼取最近的能摆的祖先。
  static List<_Bone> _pmxBones(_PmxRig rig) {
    String key(int i) => '$i:${rig.info[i].name}';
    final out = <_Bone>[];
    for (final (i, b) in rig.info.indexed) {
      final node = rig.nodes[i];
      if (!b.posable || node == null) continue;
      String? parent;
      for (var p = b.parent; p >= 0; p = rig.info[p].parent) {
        if (rig.info[p].posable && rig.nodes[p] != null) {
          parent = key(p);
          break;
        }
      }
      out.add(_Bone(key(i), node, rig.rest[i].clone(), parent));
    }
    return out;
  }

  /// PMX 骨骼：自己的姿势，加上付与（见 [pmxLocalTransforms]）。
  static void _syncPmx(_PmxRig rig, Model3DItem item) {
    final poses = <int, BonePose>{
      for (final (i, b) in rig.info.indexed)
        if (b.posable) i: ?item.bones['$i:${b.name}'],
    };
    final locals = pmxLocalTransforms(rig.info, rig.rest, poses);
    for (final (i, node) in rig.nodes.indexed) {
      node?.localTransform = locals[i] ?? rig.rest[i].clone();
    }
  }

  static List<_Bone> _vrmBones(VrmAvatar avatar) {
    final out = <_Bone>[];
    final byNode = <Node, String>{};
    for (final bone in VrmHumanBone.values) {
      final node = avatar.humanoid.node(bone);
      if (node == null) continue;
      byNode[node] = bone.name;
    }
    for (final bone in VrmHumanBone.values) {
      final node = avatar.humanoid.node(bone);
      if (node == null) continue;
      String? parent;
      for (var p = node.parent; p != null; p = p.parent) {
        final k = byNode[p];
        if (k != null) {
          parent = k;
          break;
        }
      }
      out.add(_Bone(bone.name, node, node.localTransform.clone(), parent));
    }
    return out;
  }

  /// 普通 glTF：所有蒙皮用到的关节。
  static List<_Bone> _jointBones(Node model) {
    final joints = <Node>[];
    final seen = <Node>{};
    void walk(Node n) {
      final skin = n.skin;
      if (skin != null) {
        for (final j in skin.joints) {
          if (j != null && seen.add(j)) joints.add(j);
        }
      }
      for (final c in n.children) {
        walk(c);
      }
    }

    walk(model);
    final keys = <Node, String>{
      for (final (i, j) in joints.indexed) j: '$i:${j.name.isEmpty ? '关节$i' : j.name}',
    };
    return [
      for (final j in joints)
        _Bone(keys[j]!, j, j.localTransform.clone(), () {
          for (var p = j.parent; p != null; p = p.parent) {
            final k = keys[p];
            if (k != null) return k;
          }
          return null;
        }()),
    ];
  }

  @override
  void sync(Model3DLayer state) {
    final c = state.camera;
    _camera
      ..position = c.position.clone()
      ..target = c.target.clone()
      ..fovRadiansY = c.fovY;
    final ids = {for (final m in state.models) m.id};
    for (final id in _loaded.keys.toList()) {
      if (!ids.contains(id)) {
        _scene.remove(_loaded.remove(id)!.holder);
      }
    }
    for (final item in state.models) {
      final l = _loaded[item.id];
      if (l == null) continue;
      l.holder.localTransform = item.transform;
      final avatar = l.avatar;
      if (avatar != null) {
        avatar.mtoonLighting.fromScene(_scene);
        // 先让 flutter_vrm 把人形骨骼放回原样，再套上我们的姿势。
        avatar.update(0, camera: _camera);
      }
      final rig = l.pmx;
      if (rig != null) {
        _syncPmx(rig, item);
      } else {
        for (final b in l.bones) {
          final pose = item.bones[b.key];
          if (avatar != null && pose == null) continue;
          b.node.localTransform = pose == null ? b.rest.clone() : b.rest * pose.matrix as Matrix4;
        }
      }
      if (avatar != null) {
        avatar.constraints.update();
        avatar.skinnedBounds.update();
      }
    }
    _version++;
  }

  ui.Image _render(int w, int h, double pixelRatio) {
    final rec = ui.PictureRecorder();
    final canvas = ui.Canvas(rec);
    canvas.scale(pixelRatio);
    final rect = ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
    _scene.render(_camera, canvas, viewport: rect, pixelRatio: pixelRatio);
    return rec.endRecording().toImageSync(
      math.max(1, (w * pixelRatio).round()),
      math.max(1, (h * pixelRatio).round()),
    );
  }

  @override
  void paint(ui.Canvas canvas, ui.Size size, double pixelRatio) {
    final key = (_version, size, pixelRatio);
    var frame = _frame;
    if (frame == null || _frameKey != key) {
      frame?.dispose();
      frame = _frame = _render(size.width.round(), size.height.round(), pixelRatio);
      _frameKey = key;
    }
    canvas.drawImageRect(
      frame,
      ui.Rect.fromLTWH(0, 0, frame.width.toDouble(), frame.height.toDouble()),
      ui.Offset.zero & size,
      ui.Paint()..filterQuality = ui.FilterQuality.medium,
    );
  }

  @override
  ui.Image renderImage(int width, int height) => _render(width, height, 1);

  @override
  ui.Offset? project(Vector3 world, ui.Size size) => _camera.worldToScreen(world, size);

  @override
  Ray rayAt(ui.Offset point, ui.Size size) => _camera.screenPointToRay(point, size);

  @override
  List<Bone3D> bones(String modelId) => [
    for (final b in _loaded[modelId]?.bones ?? const <_Bone>[])
      Bone3D(key: b.key, position: b.node.globalTransform.getTranslation(), parentKey: b.parentKey),
  ];

  @override
  BoneFrame? boneFrame(String modelId, String boneKey) {
    final b = _loaded[modelId]?.byKey[boneKey];
    if (b == null) return null;
    return BoneFrame(
      parentGlobal: b.node.parent?.globalTransform.clone() ?? Matrix4.identity(),
      restLocal: b.rest.clone(),
      global: b.node.globalTransform.clone(),
    );
  }

  @override
  String? pickModel(ui.Offset point, ui.Size size) {
    final ray = rayAt(point, size);
    String? best;
    var bestDist = double.infinity;
    for (final e in _loaded.entries) {
      final l = e.value;
      double? d;
      final avatar = l.avatar;
      if (avatar != null && l.humanoidHit) d = avatar.hitTest(ray)?.distance;
      d ??= _scene.raycast(ray, where: (n) => _under(n, l.holder))?.distance;
      if (d != null && d < bestDist) {
        bestDist = d;
        best = e.key;
      }
    }
    return best;
  }

  static bool _under(Node n, Node root) {
    for (Node? p = n; p != null; p = p.parent) {
      if (identical(p, root)) return true;
    }
    return false;
  }

  @override
  ({Vector3 min, Vector3 max})? bounds(String modelId) {
    final l = _loaded[modelId];
    if (l == null) return null;
    final lo = Vector3.all(double.infinity), hi = Vector3.all(-double.infinity);
    void add(Vector3 p) {
      Vector3.min(lo, p, lo);
      Vector3.max(hi, p, hi);
    }

    // 有骨骼时按骨骼算（不算背包、武器这些挂件），头顶和脚底多留一点。
    if (l.bones.isNotEmpty) {
      for (final b in l.bones) {
        add(b.node.globalTransform.getTranslation());
      }
      final head = l.humanoidHit ? l.avatar?.humanoid.worldPosition(VrmHumanBone.head) : null;
      if (head != null) add(head + Vector3(0, 0.22, 0));
      final pad = (hi - lo).length * 0.06;
      lo.sub(Vector3.all(pad));
      hi.add(Vector3.all(pad));
      return (min: lo, max: hi);
    }

    void walk(Node n) {
      add(n.globalTransform.getTranslation());
      final box = n.mesh == null ? null : n.combinedLocalBounds;
      if (box != null) {
        for (final corner in [box.min, box.max]) {
          add(n.globalTransform.transformed3(corner.clone()));
        }
      }
      for (final c in n.children) {
        walk(c);
      }
    }

    walk(l.model);
    if (!lo.x.isFinite) return null;
    return (min: lo, max: hi);
  }

  @override
  void dispose() {
    _frame?.dispose();
    _frame = null;
    for (final l in _loaded.values) {
      _scene.remove(l.holder);
    }
    _loaded.clear();
  }
}

/// 从 zip 里挑出模型文件：优先 .vrm、.glb，再 .pmx、.gltf（连同它旁边的文件）。
({String name, Model3DFormat format, Uint8List bytes, Map<String, Uint8List> resources})?
pickModelFromArchive(Map<String, Uint8List> files) {
  String? path;
  for (final ext in ['.vrm', '.glb', '.pmx', '.gltf']) {
    path = files.keys.where((k) => k.toLowerCase().endsWith(ext)).firstOrNull;
    if (path != null) break;
  }
  if (path == null) return null;
  final format = model3DFormatOf(path)!;
  final dir = path.contains('/') ? path.substring(0, path.lastIndexOf('/') + 1) : '';
  return (
    name: model3DName(path),
    format: format,
    bytes: files[path]!,
    resources: switch (format) {
      Model3DFormat.gltf => {
        for (final e in files.entries)
          if (e.key != path && e.key.startsWith(dir)) e.key.substring(dir.length): e.value,
      },
      // PMX 的贴图路径大小写、斜杠都不讲究，统一一下再找。
      Model3DFormat.pmx => {
        for (final e in files.entries)
          if (e.key != path && e.key.startsWith(dir))
            normalizeResourcePath(e.key.substring(dir.length)): e.value,
      },
      _ => const {},
    },
  );
}
