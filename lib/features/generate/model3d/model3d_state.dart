// 画布 3D 模型图层的数据：导入的模型、各模型的位置朝向大小、各骨骼的姿势、相机。
// 只用 vector_math，不碰渲染，方便测试和撤销（撤销栈里存的是 [Model3DLayer.copy]）。
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_math/vector_math.dart';

import '../../../l10n/language.dart';

/// 模型文件的种类。
enum Model3DFormat {
  /// VRM（骨骼按人形骨骼名，卡通着色）。0.x 读的时候先改写成 1.0。
  vrm,

  /// 单文件 glTF 二进制。
  glb,

  /// .gltf 加外部文件（从 zip 里来，或者自带 data: 的单文件）。
  gltf,

  /// MMD 的 PMX（贴图在 [Model3DSource.resources] 里，路径统一成小写正斜杠）。
  pmx,
}

/// 导入的模型文件（不可变，撤销记录之间共用）。
class Model3DSource {
  const Model3DSource({
    required this.name,
    required this.format,
    required this.bytes,
    this.resources = const {},
  });

  /// 显示用的名字（文件名去掉扩展名）。
  final String name;
  final Model3DFormat format;

  /// .vrm / .glb / .pmx 的内容，或者 .gltf 的 JSON。
  final Uint8List bytes;

  /// .gltf / .pmx 引用的其他文件，按相对路径。
  final Map<String, Uint8List> resources;
}

/// 一根骨骼相对它原始姿势的变化（骨骼自己的坐标系里：先移动，再旋转，再缩放）。
class BonePose {
  BonePose({Vector3? translation, Quaternion? rotation, Vector3? scale})
    : translation = translation ?? Vector3.zero(),
      rotation = rotation ?? Quaternion.identity(),
      scale = scale ?? Vector3.all(1);

  factory BonePose.fromMatrix(Matrix4 m) {
    final t = Vector3.zero(), s = Vector3.zero();
    final q = Quaternion.identity();
    m.decompose(t, q, s);
    return BonePose(translation: t, rotation: q..normalize(), scale: s);
  }

  final Vector3 translation;
  final Quaternion rotation;
  final Vector3 scale;

  Matrix4 get matrix => Matrix4.compose(translation, rotation, scale);

  bool get isIdentity =>
      translation.length2 < 1e-12 &&
      (rotation.w.abs() - 1).abs() < 1e-9 &&
      (scale - Vector3.all(1)).length2 < 1e-12;

  BonePose copy() =>
      BonePose(translation: translation.clone(), rotation: rotation.clone(), scale: scale.clone());
}

/// 图层里的一个模型。
class Model3DItem {
  Model3DItem({
    required this.id,
    required this.source,
    Vector3? position,
    Quaternion? rotation,
    Vector3? scale,
    Map<String, BonePose>? bones,
  }) : position = position ?? Vector3.zero(),
       rotation = rotation ?? Quaternion.identity(),
       scale = scale ?? Vector3.all(1),
       bones = bones ?? {};

  final String id;
  final Model3DSource source;
  Vector3 position;
  Quaternion rotation;
  Vector3 scale;

  /// 改过的骨骼：键是骨骼的名字（VRM 是人形骨骼名，glTF 是关节的序号和名字）。
  final Map<String, BonePose> bones;

  String get name => source.name;

  Matrix4 get transform => Matrix4.compose(position, rotation, scale);

  /// 官网「Reset」：模型回到原点、原来的朝向和大小（姿势不动）。
  void resetTransform() {
    position = Vector3.zero();
    rotation = Quaternion.identity();
    scale = Vector3.all(1);
  }

  Model3DItem copy() => Model3DItem(
    id: id,
    source: source,
    position: position.clone(),
    rotation: rotation.clone(),
    scale: scale.clone(),
    bones: {for (final e in bones.entries) e.key: e.value.copy()},
  );
}

/// 3D 图层的相机：位置、看向哪里、竖直视角。
class Camera3D {
  Camera3D({Vector3? position, Vector3? target, this.fovY = 30 * degrees2Radians})
    : position = position ?? Vector3(0, 0.9, -3.4),
      target = target ?? Vector3(0, 0.85, 0);

  Vector3 position;
  Vector3 target;
  double fovY;

  Camera3D copy() => Camera3D(position: position.clone(), target: target.clone(), fovY: fovY);

  Vector3 get forward => (target - position)..normalize();

  /// 屏幕向右的方向（世界坐标；flutter_scene 是左手系，right = up × forward）。
  Vector3 get right {
    final r = Vector3(0, 1, 0).cross(forward);
    if (r.length2 < 1e-9) return Vector3(1, 0, 0);
    return r..normalize();
  }

  /// 屏幕向上的方向（世界坐标）。
  Vector3 get up => forward.cross(right)..normalize();

  /// 左键拖：绕看的那一点转（往右拖相机往左绕，往下拖相机往上绕）。[dx]、[dy] 是屏幕像素。
  void orbit(double dx, double dy) {
    final offset = position - target;
    final radius = offset.length;
    if (radius < 1e-6) return;
    var yaw = math.atan2(offset.x, offset.z);
    var pitch = math.asin((offset.y / radius).clamp(-1.0, 1.0));
    yaw += dx * 0.008;
    pitch = (pitch + dy * 0.008).clamp(-1.5, 1.5);
    position =
        target +
        Vector3(
          radius * math.cos(pitch) * math.sin(yaw),
          radius * math.sin(pitch),
          radius * math.cos(pitch) * math.cos(yaw),
        );
  }

  /// 右键拖：相机和看的那一点一起平移，[viewHeight] 是画面高度（像素），让拖动跟手。
  void pan(double dx, double dy, double viewHeight) {
    final dist = (position - target).length;
    final perPixel = 2 * dist * math.tan(fovY / 2) / math.max(viewHeight, 1);
    final move = right * (-dx * perPixel) + up * (dy * perPixel);
    position += move;
    target += move;
  }

  /// 滚轮：往看的那一点靠近（[steps] 正数拉远）。
  void zoom(double steps) {
    final offset = position - target;
    final next = offset * math.pow(1.1, steps).toDouble();
    if (next.length < 0.05 || next.length > 200) return;
    position = target + next;
  }

  /// 中键拖、W/S：相机和看的那一点一起前后移动。
  void dolly(double distance) {
    final move = forward * distance;
    position += move;
    target += move;
  }

  /// A/D、Q/E：左右、上下平移 [distance]（世界单位）。
  void strafe(double right, double up) {
    final move = this.right * right + Vector3(0, up, 0);
    position += move;
    target += move;
  }

  /// 把 [min]–[max] 这个盒子整个放进画面（留一点边），水平方向还从现在这边看。
  void frameBox(Vector3 min, Vector3 max, {double aspect = 1}) {
    final dir = position - target;
    dir.y = 0;
    if (dir.length2 < 1e-9) dir.setValues(0, 0, -1);
    dir.normalize();
    final center = (min + max) / 2;
    final size = max - min;
    final halfH = size.y / 2;
    final halfW = math.max(size.x, size.z) / 2;
    final tanY = math.tan(fovY / 2), tanX = tanY * aspect;
    final dist = math.max(halfH / tanY, halfW / tanX) * 1.15 + math.max(size.x, size.z) / 2;
    target = center;
    position = center + dir * math.max(dist, 0.1);
  }
}

/// 一个 3D 图层的全部内容。
class Model3DLayer {
  Model3DLayer({List<Model3DItem>? models, Camera3D? camera, this.selectedModel, this.selectedBone})
    : models = models ?? [],
      camera = camera ?? Camera3D();

  final List<Model3DItem> models;
  Camera3D camera;

  /// 选中的模型（模型变换工具和姿势工具都对它）。
  String? selectedModel;

  /// 姿势工具选中的骨骼。
  String? selectedBone;

  Model3DItem? get selected => models.where((m) => m.id == selectedModel).firstOrNull;

  Model3DItem? byId(String id) => models.where((m) => m.id == id).firstOrNull;

  Model3DLayer copy() => Model3DLayer(
    models: [for (final m in models) m.copy()],
    camera: camera.copy(),
    selectedModel: selectedModel,
    selectedBone: selectedBone,
  );
}

/// 文件名对应的格式；不支持的返回 null。
Model3DFormat? model3DFormatOf(String fileName) {
  final ext = fileName.split('.').last.toLowerCase();
  return switch (ext) {
    'vrm' => Model3DFormat.vrm,
    'glb' => Model3DFormat.glb,
    'gltf' => Model3DFormat.gltf,
    'pmx' => Model3DFormat.pmx,
    _ => null,
  };
}

/// 骨骼显示的名字：VRM 人形骨骼按界面语言显示，其他（「序号:名字」）取名字。
String boneLabel(String key) {
  final i = key.indexOf(':');
  if (i >= 0) {
    final name = key.substring(i + 1);
    return name.isEmpty ? tr.jointNumber(key.substring(0, i)) : name;
  }
  final fixed = _humanBoneLabels[key];
  if (fixed != null) return fixed;
  for (final (prefix, side) in [('left', tr.left), ('right', tr.right)]) {
    if (!key.startsWith(prefix)) continue;
    final rest = key.substring(prefix.length);
    final part = _sidedBoneLabels[rest];
    if (part != null) return tr.sidedBone(side, part);
    for (final f in _fingerLabels.entries) {
      if (!rest.startsWith(f.key)) continue;
      // 从指根往外数第几节：拇指是 掌骨/近节/远节，其他是 近节/中节/远节。
      final joints = f.key == 'Thumb'
          ? const ['Metacarpal', 'Proximal', 'Distal']
          : const ['Proximal', 'Intermediate', 'Distal'];
      final n = joints.indexOf(rest.substring(f.key.length));
      if (n >= 0) return tr.sidedFinger(side, f.value, n + 1);
    }
  }
  return key;
}

Map<String, String> get _humanBoneLabels => {
  'hips': tr.hips,
  'spine': tr.spine,
  'chest': tr.chest,
  'upperChest': tr.upperChest,
  'neck': tr.neck,
  'head': tr.head,
  'jaw': tr.jaw,
};
Map<String, String> get _sidedBoneLabels => {
  'Eye': tr.eye,
  'Shoulder': tr.shoulder,
  'UpperArm': tr.upperArm,
  'LowerArm': tr.lowerArm,
  'Hand': tr.hand,
  'UpperLeg': tr.upperLeg,
  'LowerLeg': tr.lowerLeg,
  'Foot': tr.foot,
  'Toes': tr.toes,
};
Map<String, String> get _fingerLabels => {
  'Thumb': tr.thumb,
  'Index': tr.indexFinger,
  'Middle': tr.middleFinger,
  'Ring': tr.ringFinger,
  'Little': tr.littleFinger,
};

/// 去掉扩展名的文件名。
String model3DName(String fileName) {
  final base = fileName.split(RegExp(r'[\\/]')).last;
  final dot = base.lastIndexOf('.');
  return dot > 0 ? base.substring(0, dot) : base;
}

// ------------------------------------------------------------------ 骨骼的世界坐标变换

/// 把作用在世界坐标上的变换 [worldOp]（新的世界矩阵 = worldOp × 旧的）换成骨骼的新姿势。
/// [parentGlobal] 是父节点的世界矩阵，[restLocal] 是骨骼原始的本地矩阵。
BonePose applyWorldOp({
  required Matrix4 parentGlobal,
  required Matrix4 restLocal,
  required BonePose current,
  required Matrix4 worldOp,
}) {
  final local = restLocal * current.matrix as Matrix4;
  final global = parentGlobal * local as Matrix4;
  final next = worldOp * global as Matrix4;
  final parentInv = Matrix4.inverted(parentGlobal);
  final restInv = Matrix4.inverted(restLocal);
  return BonePose.fromMatrix(restInv * (parentInv * next) as Matrix4);
}

/// 绕世界坐标里的点 [pivot]、轴 [axis] 转 [angle]（弧度）。
Matrix4 rotationAbout(Vector3 pivot, Vector3 axis, double angle) {
  final r = Matrix4.compose(
    Vector3.zero(),
    Quaternion.axisAngle(axis.normalized(), angle),
    Vector3.all(1),
  );
  return Matrix4.translation(pivot) * r * Matrix4.translation(-pivot) as Matrix4;
}
