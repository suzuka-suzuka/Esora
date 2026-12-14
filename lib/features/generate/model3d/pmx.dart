// MMD 的 PMX 模型：读文件，再转成 VRM 1.0 的 glb 交给 flutter_vrm（卡通着色、描边、透明都用它的）。
// 贴图的解码和透明度判断在 pmx_texture.dart（要用 dart:ui）。
//
// 坐标：MMD 是左手系、模型面朝 -Z、1 单位约 8 厘米；glTF 是右手系、VRM 面朝 +Z、单位米。
// 所以 z 取反、乘 0.08，三角形顶点顺序也要倒过来。
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_math/vector_math.dart';

import '../../../l10n/language.dart';
import 'gltf_writer.dart';
import 'model3d_state.dart' show BonePose;

/// MMD 单位换成米。
const pmxScale = 0.08;

class PmxBone {
  PmxBone({
    required this.name,
    required this.nameEn,
    required this.position,
    required this.parent,
    required this.layer,
    required this.flags,
    this.appendParent = -1,
    this.appendRatio = 0,
  });

  final String name;
  final String nameEn;

  /// 模型空间里的位置（MMD 坐标）。
  final Vector3 position;
  final int parent;

  /// 变形顺序（越小越先算）。
  final int layer;
  final int flags;

  /// 付与親：跟着它转 / 移动 [appendRatio] 倍。
  final int appendParent;
  final double appendRatio;

  bool get rotatable => flags & 0x0002 != 0;
  bool get translatable => flags & 0x0004 != 0;
  bool get visible => flags & 0x0008 != 0;
  bool get enabled => flags & 0x0010 != 0;
  bool get isIk => flags & 0x0020 != 0;
  bool get appendRotate => flags & 0x0100 != 0 && appendParent >= 0;
  bool get appendTranslate => flags & 0x0200 != 0 && appendParent >= 0;
  bool get afterPhysics => flags & 0x1000 != 0;
}

class PmxMaterial {
  PmxMaterial({
    required this.name,
    required this.diffuse,
    required this.ambient,
    required this.flags,
    required this.edgeColor,
    required this.edgeSize,
    required this.texture,
    required this.sharedToon,
    required this.toon,
    required this.indexCount,
  });

  final String name;

  /// RGBA。
  final List<double> diffuse;
  final List<double> ambient;
  final int flags;
  final List<double> edgeColor;
  final double edgeSize;

  /// 贴图序号，-1 是没有。
  final int texture;

  /// true 时 [toon] 是 MMD 自带的 toon01~10（0~9），否则是贴图序号（-1 没有）。
  final bool sharedToon;
  final int toon;
  final int indexCount;

  bool get doubleSided => flags & 0x01 != 0;
  bool get edge => flags & 0x10 != 0;
}

class PmxModel {
  PmxModel({
    required this.name,
    required this.positions,
    required this.normals,
    required this.uvs,
    required this.joints,
    required this.weights,
    required this.indices,
    required this.textures,
    required this.materials,
    required this.bones,
    required this.physicsBones,
  });

  final String name;

  /// 每个顶点 3 个（MMD 坐标）。
  final Float32List positions;
  final Float32List normals;
  final Float32List uvs;

  /// 每个顶点 4 根骨骼（-1 是没有）和权重。
  final Int32List joints;
  final Float32List weights;
  final Uint32List indices;

  /// 贴图相对路径（原样，可能是反斜杠）。
  final List<String> textures;
  final List<PmxMaterial> materials;
  final List<PmxBone> bones;

  /// 跟着物理晃的骨骼（头发、裙子之类），摆姿势时不显示。
  final Set<int> physicsBones;

  int get vertexCount => positions.length ~/ 3;

  /// 要画出来的材质用到的贴图（含 toon）。
  Set<int> get usedTextures => {
    for (final m in materials)
      if (m.indexCount > 0 && m.diffuse[3] > 0) ...[
        if (m.texture >= 0) m.texture,
        if (!m.sharedToon && m.toon >= 0) m.toon,
      ],
  };

  /// 当 toon 用的贴图。
  Set<int> get toonTextures => {
    for (final m in materials)
      if (!m.sharedToon && m.toon >= 0) m.toon,
  };
}

class _Reader {
  _Reader(Uint8List bytes) : _d = ByteData.sublistView(bytes), _bytes = bytes;

  final ByteData _d;
  final Uint8List _bytes;
  int pos = 0;
  late bool utf16;

  int u8() => _d.getUint8(pos++);
  int i8() => _d.getInt8(pos++);
  int u16() => _d.getUint16((pos += 2) - 2, Endian.little);
  int i16() => _d.getInt16((pos += 2) - 2, Endian.little);
  int i32() => _d.getInt32((pos += 4) - 4, Endian.little);
  double f32() => _d.getFloat32((pos += 4) - 4, Endian.little);
  List<double> floats(int n) => [for (var i = 0; i < n; i++) f32()];
  Vector3 vec3() => Vector3(f32(), f32(), f32());

  void skip(int n) {
    pos += n;
    if (pos > _bytes.length) throw RangeError('past end');
  }

  String text() {
    final n = i32();
    if (n < 0 || pos + n > _bytes.length) throw RangeError('bad text');
    final b = Uint8List.sublistView(_bytes, pos, pos + n);
    pos += n;
    if (!utf16) return utf8.decode(b, allowMalformed: true);
    final units = Uint16List(n ~/ 2);
    final d = ByteData.sublistView(b);
    for (var i = 0; i < units.length; i++) {
      units[i] = d.getUint16(i * 2, Endian.little);
    }
    return String.fromCharCodes(units);
  }

  /// 带符号的下标（贴图、材质、骨骼、表情、刚体）。
  int index(int size) => switch (size) {
    1 => i8(),
    2 => i16(),
    _ => i32(),
  };

  /// 顶点下标（1、2 字节是无符号）。
  int vertexIndex(int size) => switch (size) {
    1 => u8(),
    2 => u16(),
    _ => i32(),
  };
}

/// 读 PMX 2.0 / 2.1。表情、显示枠只跳过；刚体只看哪些骨骼跟物理走。
PmxModel parsePmx(Uint8List bytes) {
  if (bytes.length < 4 || bytes[0] != 0x50 || bytes[1] != 0x4D || bytes[2] != 0x58) {
    throw FormatException(tr.notPmx);
  }
  final r = _Reader(bytes)..pos = 4;
  try {
    r.f32(); // 版本
    final n = r.u8();
    final g = [for (var i = 0; i < n; i++) r.u8()];
    if (g.length < 8) throw FormatException(tr.invalidPmxHeader);
    r.utf16 = g[0] == 0;
    final addUv = g[1], vSize = g[2], tSize = g[3], mSize = g[4], bSize = g[5];
    final morphSize = g[6], rbSize = g[7];

    final name = r.text();
    r.text();
    r.text();
    r.text();

    final nv = r.i32();
    if (nv < 0 || nv > bytes.length) throw FormatException(tr.invalidPmxVertices);
    final positions = Float32List(nv * 3), normals = Float32List(nv * 3), uvs = Float32List(nv * 2);
    final joints = Int32List(nv * 4)..fillRange(0, nv * 4, -1);
    final weights = Float32List(nv * 4);
    for (var i = 0; i < nv; i++) {
      for (var k = 0; k < 3; k++) {
        positions[i * 3 + k] = r.f32();
      }
      for (var k = 0; k < 3; k++) {
        normals[i * 3 + k] = r.f32();
      }
      uvs[i * 2] = r.f32();
      uvs[i * 2 + 1] = r.f32();
      r.skip(16 * addUv);
      final type = r.u8();
      final o = i * 4;
      switch (type) {
        case 0: // BDEF1
          joints[o] = r.index(bSize);
          weights[o] = 1;
        case 1: // BDEF2
          joints[o] = r.index(bSize);
          joints[o + 1] = r.index(bSize);
          final w = r.f32();
          weights[o] = w;
          weights[o + 1] = 1 - w;
        case 2 || 4: // BDEF4 / QDEF（按 BDEF4 算）
          for (var k = 0; k < 4; k++) {
            joints[o + k] = r.index(bSize);
          }
          for (var k = 0; k < 4; k++) {
            weights[o + k] = r.f32();
          }
        case 3: // SDEF（按 BDEF2 算）
          joints[o] = r.index(bSize);
          joints[o + 1] = r.index(bSize);
          final w = r.f32();
          weights[o] = w;
          weights[o + 1] = 1 - w;
          r.skip(36);
        default:
          throw FormatException(tr.invalidPmxWeight(type));
      }
      r.f32(); // 描边倍率
    }

    final ni = r.i32();
    if (ni < 0 || ni > bytes.length) throw FormatException(tr.invalidPmxFaces);
    final indices = Uint32List(ni);
    for (var i = 0; i < ni; i++) {
      indices[i] = r.vertexIndex(vSize);
    }

    final nt = r.i32();
    final textures = [for (var i = 0; i < nt; i++) r.text()];

    final nm = r.i32();
    final materials = <PmxMaterial>[];
    for (var i = 0; i < nm; i++) {
      final mName = r.text();
      r.text();
      final diffuse = r.floats(4);
      r.skip(16); // 高光颜色、强度
      final ambient = r.floats(3);
      final flags = r.u8();
      final edgeColor = r.floats(4);
      final edgeSize = r.f32();
      final texture = r.index(tSize);
      r.index(tSize); // 球面贴图
      r.u8();
      final shared = r.u8() == 1;
      final toon = shared ? r.u8() : r.index(tSize);
      r.text();
      materials.add(
        PmxMaterial(
          name: mName,
          diffuse: diffuse,
          ambient: ambient,
          flags: flags,
          edgeColor: edgeColor,
          edgeSize: edgeSize,
          texture: texture < nt ? texture : -1,
          sharedToon: shared,
          toon: shared ? toon : (toon < nt ? toon : -1),
          indexCount: r.i32(),
        ),
      );
    }

    final nb = r.i32();
    final bones = <PmxBone>[];
    for (var i = 0; i < nb; i++) {
      final bName = r.text();
      final bEn = r.text();
      final position = r.vec3();
      final parent = r.index(bSize);
      final layer = r.i32();
      final flags = r.u16();
      if (flags & 0x0001 != 0) {
        r.index(bSize);
      } else {
        r.skip(12);
      }
      var appendParent = -1;
      var appendRatio = 0.0;
      if (flags & 0x0300 != 0) {
        appendParent = r.index(bSize);
        appendRatio = r.f32();
      }
      if (flags & 0x0400 != 0) r.skip(12);
      if (flags & 0x0800 != 0) r.skip(24);
      if (flags & 0x2000 != 0) r.skip(4);
      if (flags & 0x0020 != 0) {
        r.index(bSize);
        r.skip(8);
        final links = r.i32();
        for (var k = 0; k < links; k++) {
          r.index(bSize);
          if (r.u8() == 1) r.skip(24);
        }
      }
      bones.add(
        PmxBone(
          name: bName,
          nameEn: bEn,
          position: position,
          parent: parent,
          layer: layer,
          flags: flags,
          appendParent: appendParent < nb ? appendParent : -1,
          appendRatio: appendRatio,
        ),
      );
    }

    // 后面这些读不全也不影响显示，出错就当没有物理骨骼。
    final physics = <int>{};
    try {
      final nMorph = r.i32();
      for (var i = 0; i < nMorph; i++) {
        r.text();
        r.text();
        r.u8();
        final type = r.u8();
        final count = r.i32();
        for (var k = 0; k < count; k++) {
          switch (type) {
            case 0 || 9: // 组合、翻转
              r.index(morphSize);
              r.skip(4);
            case 1: // 顶点
              r.vertexIndex(vSize);
              r.skip(12);
            case 2: // 骨骼
              r.index(bSize);
              r.skip(28);
            case 3 || 4 || 5 || 6 || 7: // UV
              r.vertexIndex(vSize);
              r.skip(16);
            case 8: // 材质
              r.index(mSize);
              r.skip(1 + 28 * 4);
            case 10: // 冲量
              r.index(rbSize);
              r.skip(1 + 24);
            default:
              throw FormatException(tr.morphType(type));
          }
        }
      }
      final nFrame = r.i32();
      for (var i = 0; i < nFrame; i++) {
        r.text();
        r.text();
        r.u8();
        final count = r.i32();
        for (var k = 0; k < count; k++) {
          r.u8() == 0 ? r.index(bSize) : r.index(morphSize);
        }
      }
      final nBody = r.i32();
      for (var i = 0; i < nBody; i++) {
        r.text();
        r.text();
        final bone = r.index(bSize);
        r.skip(1 + 2 + 1 + 36 + 20);
        final mode = r.u8();
        if (mode != 0 && bone >= 0) physics.add(bone);
      }
    } on Object {
      physics.clear();
    }

    return PmxModel(
      name: name,
      positions: positions,
      normals: normals,
      uvs: uvs,
      joints: joints,
      weights: weights,
      indices: indices,
      textures: textures,
      materials: materials,
      bones: bones,
      physicsBones: physics,
    );
  } on RangeError {
    throw FormatException(tr.incompletePmx);
  }
}

// ------------------------------------------------------------------ 转成 glb

/// 贴图里透明的情况。
enum PmxAlpha {
  /// 不透明。
  none,

  /// 只有全透明和不透明（镂空），按 MASK 画。
  binary,

  /// 有大片半透明，按 BLEND 画。
  soft,
}

/// 准备好放进 glb 的一张贴图。
class PmxTexture {
  const PmxTexture({
    required this.bytes,
    required this.mimeType,
    this.alpha = PmxAlpha.none,
    this.toonShadow,
  });

  /// 平台能解的图片（png / jpg / bmp / gif）。
  final Uint8List bytes;
  final String mimeType;
  final PmxAlpha alpha;

  /// 当 toon 用时，最暗处（最底下一行）的颜色，sRGB 0~1。
  final List<double>? toonShadow;
}

/// 一根 PMX 骨骼在 glb 里的信息（节点序号就是骨骼序号）。
class PmxBoneInfo {
  const PmxBoneInfo({
    required this.name,
    required this.posable,
    required this.parent,
    required this.appendParent,
    required this.appendRatio,
    required this.appendRotate,
    required this.appendTranslate,
  });

  final String name;

  /// 摆姿势时显示出来（看得见、能动、不是 IK、不跟物理）。
  final bool posable;
  final int parent;
  final int appendParent;
  final double appendRatio;
  final bool appendRotate;
  final bool appendTranslate;
}

class PmxConversion {
  const PmxConversion({required this.glb, required this.bones, required this.humanoidComplete});

  /// VRM 1.0 格式的 glb。
  final Uint8List glb;
  final List<PmxBoneInfo> bones;

  /// 按标准骨骼名找全了 VRM 要求的人形骨骼（否则补的是空节点，不能拿来点选）。
  final bool humanoidComplete;
}

String _normName(String s) {
  final b = StringBuffer();
  for (final c in s.trim().runes) {
    // 全角数字、字母换成半角（「左親指０」「左足ＩＫ」）。
    if ((c >= 0xFF10 && c <= 0xFF19) ||
        (c >= 0xFF21 && c <= 0xFF3A) ||
        (c >= 0xFF41 && c <= 0xFF5A)) {
      b.writeCharCode(c - 0xFEE0);
    } else {
      b.writeCharCode(c);
    }
  }
  return b.toString();
}

/// 标准骨骼名对应的 VRM 人形骨骼（左边的；右边把「左」换成「右」）。
const _humanoidNames = <String, List<String>>{
  'spine': ['上半身'],
  'chest': ['上半身2'],
  'upperChest': ['上半身3'],
  'neck': ['首'],
  'head': ['頭'],
  'Eye': ['目'],
  'Shoulder': ['肩'],
  'UpperArm': ['腕'],
  'LowerArm': ['ひじ', '肘'],
  'Hand': ['手首'],
  'UpperLeg': ['足D', '足'],
  'LowerLeg': ['ひざD', 'ひざ', '膝'],
  'Foot': ['足首D', '足首'],
  'Toes': ['足先EX', 'つま先EX', 'つま先'],
  'ThumbMetacarpal': ['親指0'],
  'ThumbProximal': ['親指1'],
  'ThumbDistal': ['親指2'],
  'IndexProximal': ['人指1'],
  'IndexIntermediate': ['人指2'],
  'IndexDistal': ['人指3'],
  'MiddleProximal': ['中指1'],
  'MiddleIntermediate': ['中指2'],
  'MiddleDistal': ['中指3'],
  'RingProximal': ['薬指1'],
  'RingIntermediate': ['薬指2'],
  'RingDistal': ['薬指3'],
  'LittleProximal': ['小指1'],
  'LittleIntermediate': ['小指2'],
  'LittleDistal': ['小指3'],
};

const _requiredHumanoid = [
  'hips', 'spine', 'head', //
  'leftUpperLeg', 'leftLowerLeg', 'leftFoot', 'rightUpperLeg', 'rightLowerLeg', 'rightFoot',
  'leftUpperArm', 'leftLowerArm', 'leftHand', 'rightUpperArm', 'rightLowerArm', 'rightHand',
];

/// 按 MMD 标准骨骼名找 VRM 人形骨骼（值是骨骼序号）。
Map<String, int> pmxHumanoid(List<PmxBone> bones, List<int> parents) {
  final byName = <String, int>{};
  for (final (i, b) in bones.indexed) {
    byName.putIfAbsent(_normName(b.name), () => i);
  }
  final out = <String, int>{};
  for (final e in _humanoidNames.entries) {
    final sided = e.key[0] == e.key[0].toUpperCase();
    for (final (side, prefix) in sided ? [('left', '左'), ('right', '右')] : [('', '')]) {
      for (final n in e.value) {
        final i = byName['$prefix$n'];
        if (i != null) {
          out[sided ? '$side${e.key}' : e.key] = i;
          break;
        }
      }
    }
  }
  // 臀部要是上半身和腿共同的祖先：腰 > グルーブ > センター > 下半身（不行就不设）。
  bool isAncestor(int a, int? b) {
    for (var p = b == null ? -1 : parents[b]; p >= 0; p = parents[p]) {
      if (p == a) return true;
    }
    return false;
  }

  for (final n in ['腰', 'グルーブ', 'センター', '下半身']) {
    final i = byName[n];
    if (i != null && isAncestor(i, out['spine']) && isAncestor(i, out['leftUpperLeg'])) {
      out['hips'] = i;
      break;
    }
  }
  return out;
}

/// 父骨骼（越界或成环的当作根）。
List<int> _parents(List<PmxBone> bones) {
  final n = bones.length;
  final parents = [for (final b in bones) b.parent >= 0 && b.parent < n ? b.parent : -1];
  for (var i = 0; i < n; i++) {
    final seen = <int>{i};
    for (var p = parents[i]; p >= 0; p = parents[p]) {
      if (!seen.add(p)) {
        parents[i] = -1;
        break;
      }
    }
  }
  return parents;
}

Vector3 _toGltf(Vector3 p) => Vector3(p.x * pmxScale, p.y * pmxScale, -p.z * pmxScale);

double _clamp01(double v) => v.isNaN ? 0 : v.clamp(0.0, 1.0);

/// 把 [model] 转成 VRM 1.0 的 glb。[textures] 和 `model.textures` 一一对应（没有的是 null）。
PmxConversion buildPmxGlb(PmxModel model, List<PmxTexture?> textures) {
  final bones = model.bones;
  final nb = bones.length;
  final parents = _parents(bones);
  final bin = GltfBinBuilder();

  // 骨骼节点：序号和骨骼序号一样，根骨骼挂在场景上。
  final nodes = <Map<String, dynamic>>[];
  final children = List.generate(nb, (_) => <int>[]);
  for (var i = 0; i < nb; i++) {
    if (parents[i] >= 0) children[parents[i]].add(i);
  }
  for (var i = 0; i < nb; i++) {
    final p = _toGltf(bones[i].position);
    final t = parents[i] >= 0 ? p - _toGltf(bones[parents[i]].position) : p;
    nodes.add({
      'name': bones[i].name.isEmpty ? 'bone_$i' : bones[i].name,
      'translation': [t.x, t.y, t.z],
      if (children[i].isNotEmpty) 'children': children[i],
    });
  }
  final roots = [
    for (var i = 0; i < nb; i++)
      if (parents[i] < 0) i,
  ];

  // 贴图：用到的才放进去。
  final images = <Map<String, dynamic>>[];
  final gltfTextures = <Map<String, dynamic>>[];
  final textureSlot = <int, int>{};
  int? slotOf(int index) {
    if (index < 0 || index >= textures.length) return null;
    final t = textures[index];
    if (t == null) return null;
    return textureSlot.putIfAbsent(index, () {
      images.add({'bufferView': bin.addBytes(t.bytes), 'mimeType': t.mimeType});
      gltfTextures.add({'source': images.length - 1, 'sampler': 0});
      return gltfTextures.length - 1;
    });
  }

  // 材质和网格：每个材质一段，只带它用到的顶点。
  final materials = <Map<String, dynamic>>[];
  final primitives = <Map<String, dynamic>>[];
  final remap = Int32List(model.vertexCount);
  final wide = nb > 255;
  var offset = 0;
  for (final m in model.materials) {
    final start = offset;
    offset += m.indexCount;
    if (m.indexCount < 3 || m.diffuse[3] <= 0 || offset > model.indices.length) continue;

    remap.fillRange(0, remap.length, -1);
    final used = <int>[];
    final tris = Uint32List(m.indexCount - m.indexCount % 3);
    int local(int v) {
      if (v >= model.vertexCount) throw FormatException(tr.missingPmxVertex);
      if (remap[v] < 0) {
        remap[v] = used.length;
        used.add(v);
      }
      return remap[v];
    }

    for (var k = 0; k < tris.length; k += 3) {
      // 倒过来：a, c, b。
      tris[k] = local(model.indices[start + k]);
      tris[k + 1] = local(model.indices[start + k + 2]);
      tris[k + 2] = local(model.indices[start + k + 1]);
    }
    final count = used.length;
    final pos = Float32List(count * 3), nor = Float32List(count * 3), uv = Float32List(count * 2);
    final jo = Uint16List(count * 4), we = Float32List(count * 4);
    for (final (o, v) in used.indexed) {
      pos[o * 3] = model.positions[v * 3] * pmxScale;
      pos[o * 3 + 1] = model.positions[v * 3 + 1] * pmxScale;
      pos[o * 3 + 2] = -model.positions[v * 3 + 2] * pmxScale;
      var nx = model.normals[v * 3], ny = model.normals[v * 3 + 1], nz = -model.normals[v * 3 + 2];
      final len = Vector3(nx, ny, nz).length;
      if (len > 1e-6 && len.isFinite) {
        nx /= len;
        ny /= len;
        nz /= len;
      } else {
        (nx, ny, nz) = (0.0, 1.0, 0.0);
      }
      nor
        ..[o * 3] = nx
        ..[o * 3 + 1] = ny
        ..[o * 3 + 2] = nz;
      uv
        ..[o * 2] = model.uvs[v * 2]
        ..[o * 2 + 1] = model.uvs[v * 2 + 1];
      // 权重：去掉无效骨骼、合并重复的，再归一。
      final acc = <int, double>{};
      for (var k = 0; k < 4; k++) {
        final b = model.joints[v * 4 + k];
        final w = model.weights[v * 4 + k];
        if (b < 0 || b >= nb || !(w > 0)) continue;
        acc[b] = (acc[b] ?? 0) + w;
      }
      if (acc.isEmpty && nb > 0) acc[0] = 1;
      final total = acc.values.fold(0.0, (a, b) => a + b);
      for (final (k, e) in acc.entries.take(4).indexed) {
        jo[o * 4 + k] = e.key;
        we[o * 4 + k] = e.value / total;
      }
    }
    final attributes = <String, int>{
      'POSITION': bin.addFloats(pos, 'VEC3', withBounds: true),
      'NORMAL': bin.addFloats(nor, 'VEC3'),
      'TEXCOORD_0': bin.addFloats(uv, 'VEC2'),
      if (nb > 0) 'JOINTS_0': bin.addJoints(jo, wide: wide),
      if (nb > 0) 'WEIGHTS_0': bin.addFloats(we, 'VEC4'),
    };
    materials.add(_material(m, slotOf(m.texture), textures, m.texture));
    primitives.add({
      'attributes': attributes,
      'indices': bin.addIndices(tris),
      'material': materials.length - 1,
    });
  }

  final meshNode = nodes.length;
  nodes.add({'name': 'pmx_mesh', 'mesh': 0, if (nb > 0) 'skin': 0});
  roots.add(meshNode);

  // 人形骨骼：找不全的补空节点，让 flutter_vrm 能读。
  final humanoid = pmxHumanoid(bones, parents);
  final complete = _requiredHumanoid.every(humanoid.containsKey);
  final humanBones = <String, dynamic>{
    for (final e in humanoid.entries) e.key: {'node': e.value},
  };
  final missing = [
    for (final b in _requiredHumanoid)
      if (!humanoid.containsKey(b)) b,
  ];
  if (missing.isNotEmpty) {
    final holder = nodes.length;
    nodes.add({'name': 'pmx_humanoid_placeholders', 'children': <int>[]});
    roots.add(holder);
    for (final b in missing) {
      (nodes[holder]['children'] as List).add(nodes.length);
      humanBones[b] = {'node': nodes.length};
      nodes.add({'name': 'pmx_placeholder_$b'});
    }
  }

  final json = <String, dynamic>{
    'asset': {'version': '2.0', 'generator': 'Esora PMX'},
    'extensionsUsed': ['VRMC_vrm', 'VRMC_materials_mtoon'],
    'extensions': {
      'VRMC_vrm': {
        'specVersion': '1.0',
        'meta': {
          'name': model.name,
          'authors': ['unknown'],
          'licenseUrl': 'https://vrm.dev/licenses/1.0/',
        },
        'humanoid': {'humanBones': humanBones},
      },
    },
    'scene': 0,
    'scenes': [
      {'nodes': roots},
    ],
    'nodes': nodes,
    'meshes': [
      {'name': 'pmx', 'primitives': primitives},
    ],
    'materials': materials,
    if (gltfTextures.isNotEmpty) 'textures': gltfTextures,
    if (images.isNotEmpty) 'images': images,
    'samplers': [
      {'magFilter': 9729, 'minFilter': 9987, 'wrapS': 10497, 'wrapT': 10497},
    ],
  };
  if (nb > 0) {
    final ibm = Float32List(nb * 16);
    for (var i = 0; i < nb; i++) {
      final p = _toGltf(bones[i].position);
      for (var k = 0; k < 4; k++) {
        ibm[i * 16 + k * 5] = 1;
      }
      ibm[i * 16 + 12] = -p.x;
      ibm[i * 16 + 13] = -p.y;
      ibm[i * 16 + 14] = -p.z;
    }
    json['skins'] = [
      {
        'joints': [for (var i = 0; i < nb; i++) i],
        'inverseBindMatrices': bin.addFloats(ibm, 'MAT4', vertex: false),
      },
    ];
  }
  final data = bin.takeBytes();
  json['accessors'] = bin.accessors;
  json['bufferViews'] = bin.bufferViews;
  json['buffers'] = [
    {'byteLength': data.length},
  ];

  return PmxConversion(
    glb: writeGlb(json, data),
    humanoidComplete: complete,
    bones: [
      for (final (i, b) in bones.indexed)
        PmxBoneInfo(
          name: b.name,
          posable:
              b.visible &&
              b.enabled &&
              (b.rotatable || b.translatable) &&
              !b.isIk &&
              !_normName(b.name).contains('IK') &&
              !model.physicsBones.contains(i),
          parent: parents[i],
          appendParent: b.appendParent,
          appendRatio: b.appendRatio,
          appendRotate: b.appendRotate,
          appendTranslate: b.appendTranslate,
        ),
    ],
  );
}

/// PMX 材质换成 MToon：亮面是 MMD 的「环境色 + 漫反射 × 0.6」，暗面按 toon 贴图最底下的颜色压暗。
Map<String, dynamic> _material(
  PmxMaterial m,
  int? textureSlot,
  List<PmxTexture?> textures,
  int textureIndex,
) {
  final lit = [for (var i = 0; i < 3; i++) _clamp01(m.ambient[i] + m.diffuse[i] * 0.6)];
  final PmxTexture? toonTex = !m.sharedToon && m.toon >= 0 && m.toon < textures.length
      ? textures[m.toon]
      : null;
  final List<double> shade;
  final double toony;
  if (toonTex?.toonShadow case final s?) {
    shade = [for (var i = 0; i < 3; i++) lit[i] * s[i]];
    toony = 0.9;
  } else if (m.sharedToon || (!m.sharedToon && m.toon >= 0)) {
    shade = [for (var i = 0; i < 3; i++) lit[i] * 0.8];
    toony = 0.9;
  } else {
    // 没有 toon：MMD 按普通光照算，背光处只剩环境色。
    shade = [for (var i = 0; i < 3; i++) _clamp01(m.ambient[i])];
    toony = 0.5;
  }
  final alpha = textureSlot == null ? PmxAlpha.none : textures[textureIndex]!.alpha;
  final blend = m.diffuse[3] < 0.999 || alpha == PmxAlpha.soft;
  final alphaMode = blend ? 'BLEND' : (alpha == PmxAlpha.binary ? 'MASK' : 'OPAQUE');
  final edge = m.edge && m.edgeSize > 0 && m.edgeColor[3] > 0;
  return {
    'name': m.name,
    'pbrMetallicRoughness': {
      'baseColorFactor': [...lit.map(srgbToLinear), _clamp01(m.diffuse[3])],
      if (textureSlot != null) 'baseColorTexture': {'index': textureSlot},
      'metallicFactor': 0.0,
      'roughnessFactor': 1.0,
    },
    'alphaMode': alphaMode,
    if (alphaMode == 'MASK') 'alphaCutoff': 0.5,
    'doubleSided': m.doubleSided,
    'extensions': {
      'VRMC_materials_mtoon': {
        'specVersion': '1.0',
        // MMD 画半透明时也写深度。
        'transparentWithZWrite': true,
        'shadeColorFactor': shade.map(srgbToLinear).toList(),
        if (textureSlot != null) 'shadeMultiplyTexture': {'index': textureSlot},
        'shadingToonyFactor': toony,
        'shadingShiftFactor': 0.0,
        'outlineWidthMode': edge ? 'screenCoordinates' : 'none',
        // MMD 的描边粗细跟远近无关，按屏幕高的比例给。
        'outlineWidthFactor': edge ? m.edgeSize * 0.003 : 0.0,
        'outlineColorFactor': [for (var i = 0; i < 3; i++) srgbToLinear(_clamp01(m.edgeColor[i]))],
        'outlineLightingMixFactor': 0.0,
      },
    },
  };
}

/// 贴图路径统一成小写、正斜杠、去掉 ./ 和 ..（找 zip 里或磁盘上的文件用）。
String normalizeResourcePath(String path) {
  final out = <String>[];
  for (final part in path.replaceAll('\\', '/').toLowerCase().split('/')) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') {
      if (out.isNotEmpty) out.removeLast();
      continue;
    }
    out.add(part);
  }
  return out.join('/');
}

// ------------------------------------------------------------------ 摆姿势

/// 按 [poses]（骨骼序号 → 相对原始姿势的变化）算出每根骨骼的本地矩阵；null 是保持 [rest]。
/// 除了自己的姿势，还算付与：跟着付与親转 / 移动一定比例（比如眼睛跟「両目」、
/// 「左足D」跟「左足」）。付与親自己也有付与时，用它付与来的那部分（和 MMD 一样）。
List<Matrix4?> pmxLocalTransforms(
  List<PmxBoneInfo> info,
  List<Matrix4> rest,
  Map<int, BonePose> poses,
) {
  final n = info.length;
  final appendRot = List<Quaternion?>.filled(n, null);
  final appendMove = List<Vector3?>.filled(n, null);
  final visiting = List<bool>.filled(n, false);

  void solve(int i) {
    final b = info[i];
    if (appendRot[i] != null || appendMove[i] != null || visiting[i]) return;
    if (!b.appendRotate && !b.appendTranslate) return;
    final src = b.appendParent;
    if (src < 0 || src >= n || src == i) return;
    visiting[i] = true;
    solve(src);
    visiting[i] = false;
    final s = info[src];
    if (b.appendRotate) {
      final q =
          (s.appendRotate ? appendRot[src] : null) ?? poses[src]?.rotation ?? Quaternion.identity();
      appendRot[i] = _scaledRotation(q, b.appendRatio);
    }
    if (b.appendTranslate) {
      final t =
          (s.appendTranslate ? appendMove[src] : null) ?? poses[src]?.translation ?? Vector3.zero();
      appendMove[i] = t * b.appendRatio;
    }
  }

  final out = List<Matrix4?>.filled(n, null);
  for (var i = 0; i < n; i++) {
    solve(i);
    final pose = poses[i];
    final ar = appendRot[i], am = appendMove[i];
    if (pose == null && ar == null && am == null) continue;
    final r = pose?.rotation.clone() ?? Quaternion.identity();
    final t = pose?.translation.clone() ?? Vector3.zero();
    final rot = ar == null ? r : r * ar;
    if (am != null) t.add(am);
    out[i] =
        rest[i] * Matrix4.compose(t, rot..normalize(), pose?.scale ?? Vector3.all(1)) as Matrix4;
  }
  return out;
}

/// 把旋转 [q] 按比例缩放（负数就是反过来转）。
Quaternion _scaledRotation(Quaternion q, double ratio) {
  var x = q.x, y = q.y, z = q.z, w = q.w;
  if (w < 0) (x, y, z, w) = (-x, -y, -z, -w);
  final s = math.sqrt(x * x + y * y + z * z);
  if (s < 1e-9) return Quaternion.identity();
  final angle = 2 * math.atan2(s, w) * ratio;
  return Quaternion.axisAngle(Vector3(x / s, y / s, z / s), angle);
}
