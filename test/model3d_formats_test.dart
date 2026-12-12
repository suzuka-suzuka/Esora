// 3D 图层的 PMX、VRM 0.x 读入：用代码生成的小文件测解析和转换（不碰显卡）。
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:esora/features/generate/canvas_document.dart';
import 'package:esora/features/generate/model3d/gltf_writer.dart';
import 'package:esora/features/generate/model3d/model3d_editor.dart';
import 'package:esora/features/generate/model3d/model3d_engine.dart';
import 'package:esora/features/generate/model3d/model3d_state.dart';
import 'package:esora/features/generate/model3d/pmx.dart';
import 'package:esora/features/generate/model3d/pmx_texture.dart';
import 'package:esora/features/generate/model3d/vrm0.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_vrm/flutter_vrm.dart' show GlbContainer, VrmDocument, VrmHumanBone;
import 'package:vector_math/vector_math.dart' hide Colors;

import 'model3d_test.dart' show FakeEngine;

// ------------------------------------------------------------------ 生成 PMX

class _Bone {
  const _Bone(
    this.name,
    this.x,
    this.y,
    this.z,
    this.parent, {
    this.flags = 0x1A,
    this.append = -1,
    this.ratio = 0,
    this.ik,
  });

  final String name;
  final double x, y, z;
  final int parent;
  final int flags;
  final int append;
  final double ratio;

  /// IK：目标骨骼、链接骨骼（第一根带角度限制）。
  final (int, List<int>)? ik;
}

const _bones = [
  _Bone('センター', 0, 8, 0, -1, flags: 0x1E), // 0
  _Bone('上半身', 0, 10, 0, 0), // 1
  _Bone('首', 0, 14, 0, 1), // 2
  _Bone('頭', 0, 15, 0, 2), // 3
  _Bone('下半身', 0, 10, 0, 0), // 4
  _Bone('左足', 1, 9, 0, 4), // 5
  _Bone('左ひざ', 1, 5, 0, 5), // 6
  _Bone('左足首', 1, 1, 0, 6), // 7
  _Bone('右足', -1, 9, 0, 4), // 8
  _Bone('右ひざ', -1, 5, 0, 8), // 9
  _Bone('右足首', -1, 1, 0, 9), // 10
  _Bone('左腕', 2, 13, 0, 1), // 11
  _Bone('左ひじ', 4, 13, 0, 11), // 12
  _Bone('左手首', 6, 13, 0, 12), // 13
  _Bone('右腕', -2, 13, 0, 1), // 14
  _Bone('右ひじ', -4, 13, 0, 14), // 15
  _Bone('右手首', -6, 13, 0, 15), // 16
  _Bone('両目', 0, 15.5, -1, 3), // 17
  _Bone('左目', 0.3, 15.5, -0.5, 3, flags: 0x11A, append: 17, ratio: 0.5), // 18
  _Bone('左足ＩＫ', 1, 1, 0, 0, flags: 0x3E, ik: (7, [6, 5])), // 19
  _Bone('髪', 0, 15, 1, 3), // 20：跟物理
  _Bone('左足D', 1, 9, 0, 4, flags: 0x112, append: 5, ratio: 1), // 21：看不见
];

/// 一个小 PMX：四个顶点（四种权重类型）、三个材质（第二个全透明）、上面这些骨骼、
/// 表情 / 显示枠 / 刚体各一点（测跳过）。[sizes] 是 顶点/贴图/材质/骨骼/表情/刚体 下标的字节数。
Uint8List _pmx({bool utf8Text = false, List<int> sizes = const [1, 1, 1, 1, 1, 1]}) {
  final b = BytesBuilder();
  void u8(int v) => b.addByte(v & 0xFF);
  void i32(int v) => b.add((ByteData(4)..setInt32(0, v, Endian.little)).buffer.asUint8List());
  void u16(int v) => b.add((ByteData(2)..setUint16(0, v, Endian.little)).buffer.asUint8List());
  void f32(double v) => b.add((ByteData(4)..setFloat32(0, v, Endian.little)).buffer.asUint8List());
  void floats(List<double> v) => v.forEach(f32);
  void text(String s) {
    final bytes = utf8Text
        ? utf8.encode(s)
        : Uint8List.fromList([
            for (final c in s.codeUnits) ...[c & 0xFF, c >> 8],
          ]);
    i32(bytes.length);
    b.add(bytes);
  }

  void index(int size, int v) {
    final d = ByteData(4);
    switch (size) {
      case 1:
        d.setInt8(0, v);
      case 2:
        d.setInt16(0, v, Endian.little);
      default:
        d.setInt32(0, v, Endian.little);
    }
    b.add(d.buffer.asUint8List(0, size));
  }

  final [vS, tS, mS, bS, morphS, rbS] = sizes;
  void vIndex(int v) => vS == 4 ? index(4, v) : index(vS, v);

  b.add(ascii.encode('PMX '));
  f32(2.0);
  u8(8);
  for (final g in [utf8Text ? 1 : 0, 1, vS, tS, mS, bS, morphS, rbS]) {
    u8(g);
  }
  text('テストちゃん');
  text('test');
  text('');
  text('');

  // 顶点：(x, y, z)、权重。
  i32(4);
  void vertex(List<double> p, void Function() weight) {
    floats(p);
    floats([0, 0, -1]); // 法线朝 -Z（MMD 里的正面）
    floats([p[0], p[1]]);
    floats([9, 9, 9, 9]); // 1 组追加 UV
    weight();
    f32(1); // 描边倍率
  }

  vertex([0, 0, 0], () {
    u8(0);
    index(bS, 3);
  });
  vertex([1, 0, 0.5], () {
    u8(1);
    index(bS, 5);
    index(bS, 6);
    f32(0.3);
  });
  vertex([0, 1, 0], () {
    u8(2);
    for (final j in [1, 2, 1, -1]) {
      index(bS, j);
    }
    floats([0.2, 0.3, 0.1, 0.4]);
  });
  vertex([1, 1, 0], () {
    u8(3);
    index(bS, 11);
    index(bS, 12);
    f32(0.75);
    floats(List.filled(9, 0));
  });

  // 面：材质 0 两个三角形，材质 1（全透明）一个，材质 2 一个。
  final faces = [0, 1, 2, 2, 1, 3, 0, 1, 2, 1, 3, 2];
  i32(faces.length);
  faces.forEach(vIndex);

  i32(2);
  text(r'tex\Body.png');
  text('tex/eye.tga');

  void material(String name, List<double> diffuse, int flags, int texture, int count) {
    text(name);
    text('');
    floats(diffuse);
    floats([0, 0, 0, 5]);
    floats([0.5, 0.5, 0.5]);
    u8(flags);
    floats([0.2, 0.2, 0.2, 1]);
    f32(1);
    index(tS, texture);
    index(tS, -1);
    u8(0);
    u8(1); // 共用 toon
    u8(2);
    text('');
    i32(count);
  }

  i32(3);
  material('体', [1, 1, 1, 1], 0x11, 0, 6);
  material('消える', [1, 1, 1, 0], 0, -1, 3);
  material('目', [1, 1, 1, 0.5], 0, 1, 3);

  i32(_bones.length);
  for (final bone in _bones) {
    text(bone.name);
    text('');
    floats([bone.x, bone.y, bone.z]);
    index(bS, bone.parent);
    i32(0);
    final flags = bone.flags | 0x0001;
    u16(flags);
    index(bS, -1); // 尾端连到骨骼
    if (flags & 0x0300 != 0) {
      index(bS, bone.append);
      f32(bone.ratio);
    }
    final ik = bone.ik;
    if (ik != null) {
      index(bS, ik.$1);
      i32(40);
      f32(1);
      i32(ik.$2.length);
      for (final (k, link) in ik.$2.indexed) {
        index(bS, link);
        u8(k == 0 ? 1 : 0);
        if (k == 0) floats([-3, 0, 0, 0, 0, 0]);
      }
    }
  }

  // 表情：一个顶点表情、一个材质表情。
  i32(2);
  text('あ');
  text('');
  u8(1);
  u8(1);
  i32(1);
  vIndex(0);
  floats([0, 0.1, 0]);
  text('照れ');
  text('');
  u8(4);
  u8(8);
  i32(1);
  index(mS, 0);
  u8(0);
  floats(List.filled(28, 0));

  // 显示枠。
  i32(1);
  text('Root');
  text('');
  u8(1);
  i32(2);
  u8(0);
  index(bS, 0);
  u8(1);
  index(morphS, 0);

  // 刚体：髪 跟物理，頭 跟骨骼。
  i32(2);
  for (final (bone, mode) in [(20, 1), (3, 0)]) {
    text('rb');
    text('');
    index(bS, bone);
    u8(0);
    u16(0xFFFF);
    u8(0);
    floats(List.filled(9, 0));
    floats(List.filled(5, 0));
    u8(mode);
  }
  i32(0); // 关节
  return b.takeBytes();
}

Map<String, dynamic> _glbJson(Uint8List glb) => GlbContainer.parse(glb).json;

List<double> _floats(Uint8List glb, Map<String, dynamic> json, int accessor) {
  final a = (json['accessors'] as List)[accessor] as Map<String, dynamic>;
  final v = (json['bufferViews'] as List)[a['bufferView'] as int] as Map<String, dynamic>;
  final bin = GlbContainer.parse(glb).binary!;
  final off = v['byteOffset'] as int;
  return bin.buffer.asFloat32List(bin.offsetInBytes + off, (v['byteLength'] as int) ~/ 4).toList();
}

List<int> _ints(Uint8List glb, Map<String, dynamic> json, int accessor) {
  final a = (json['accessors'] as List)[accessor] as Map<String, dynamic>;
  final v = (json['bufferViews'] as List)[a['bufferView'] as int] as Map<String, dynamic>;
  final bin = GlbContainer.parse(glb).binary!;
  final off = bin.offsetInBytes + (v['byteOffset'] as int);
  final len = v['byteLength'] as int;
  return switch (a['componentType']) {
    5121 => bin.buffer.asUint8List(off, len).toList(),
    5123 => bin.buffer.asUint16List(off, len ~/ 2).toList(),
    _ => bin.buffer.asUint32List(off, len ~/ 4).toList(),
  };
}

final _png = PmxTexture(
  bytes: Uint8List.fromList([1, 2, 3, 4]),
  mimeType: 'image/png',
  alpha: PmxAlpha.binary,
);

void main() {
  group('PMX', () {
    for (final (label, utf8Text, sizes) in [
      ('UTF-16、1 字节下标', false, const [1, 1, 1, 1, 1, 1]),
      ('UTF-8、2 / 4 字节下标', true, const [2, 2, 2, 2, 2, 4]),
      ('4 字节顶点下标', false, const [4, 1, 1, 2, 1, 1]),
    ]) {
      test('读文件：$label', () {
        final m = parsePmx(_pmx(utf8Text: utf8Text, sizes: sizes));
        expect(m.name, 'テストちゃん');
        expect(m.vertexCount, 4);
        expect(m.indices, [0, 1, 2, 2, 1, 3, 0, 1, 2, 1, 3, 2]);
        expect(m.textures, [r'tex\Body.png', 'tex/eye.tga']);
        expect(m.materials.map((e) => e.name), ['体', '消える', '目']);
        expect(m.materials.first.doubleSided, true);
        expect(m.materials.first.edge, true);
        expect(m.bones.length, _bones.length);
        expect(m.bones[18].appendRotate, true);
        expect(m.bones[18].appendParent, 17);
        expect(m.bones[19].isIk, true);
        expect(m.physicsBones, {20});
        // BDEF2、BDEF4（-1 是没有）、SDEF。
        expect(m.joints.sublist(4, 8), [5, 6, -1, -1]);
        expect(m.weights[4], closeTo(0.3, 1e-6));
        expect(m.weights[5], closeTo(0.7, 1e-6));
        expect(m.joints.sublist(8, 12), [1, 2, 1, -1]);
        expect(m.joints.sublist(12, 14), [11, 12]);
        expect(m.usedTextures, {0, 1});
      });
    }

    test('不是 PMX、文件不完整都报格式错误', () {
      expect(() => parsePmx(Uint8List.fromList(ascii.encode('PMD '))), throwsFormatException);
      final full = _pmx();
      expect(() => parsePmx(Uint8List.sublistView(full, 0, 300)), throwsFormatException);
    });

    test('转成 VRM 1.0：坐标、骨骼、人形骨骼、材质', () {
      final model = parsePmx(_pmx());
      final conv = buildPmxGlb(model, [_png, null]);
      final json = _glbJson(conv.glb);
      // flutter_vrm 能读（人形骨骼找全了）。
      final doc = VrmDocument.fromGltfJson(json);
      expect(conv.humanoidComplete, true);
      expect(doc.humanBones[VrmHumanBone.hips], 0, reason: 'センター 是上半身和腿共同的祖先');
      expect(doc.humanBones[VrmHumanBone.leftUpperLeg], 21, reason: '有 D 骨骼时用会变形的那根');
      expect(doc.humanBones[VrmHumanBone.rightUpperLeg], 8);
      expect(doc.humanBones[VrmHumanBone.leftEye], 18);

      final nodes = (json['nodes'] as List).cast<Map<String, dynamic>>();
      expect(nodes.length, _bones.length + 1);
      expect(nodes[5]['name'], '左足');
      // 相对父骨骼，乘 0.08，z 取反。
      final t5 = (nodes[5]['translation'] as List).cast<double>();
      expect(t5[0], closeTo(0.08, 1e-6));
      expect(t5[1], closeTo(-0.08, 1e-6));
      final t17 = (nodes[17]['translation'] as List).cast<double>();
      expect(t17[2], closeTo(0.08, 1e-6));
      expect((json['scenes'] as List).first['nodes'], [0, _bones.length]);

      // 全透明的材质不画；镂空贴图是 MASK，漫反射半透明是 BLEND。
      final materials = (json['materials'] as List).cast<Map<String, dynamic>>();
      expect(materials.map((m) => m['name']), ['体', '目']);
      expect(materials[0]['alphaMode'], 'MASK');
      expect(materials[0]['doubleSided'], true);
      final mtoon = (materials[0]['extensions'] as Map)['VRMC_materials_mtoon'] as Map;
      expect(mtoon['outlineWidthMode'], 'screenCoordinates');
      expect(mtoon['shadeMultiplyTexture'], {'index': 0});
      // 亮面 = 环境色 0.5 + 漫反射 1 × 0.6 → 1；暗面是共用 toon，压到 0.8。
      expect((materials[0]['pbrMetallicRoughness'] as Map)['baseColorFactor'], [
        1.0,
        1.0,
        1.0,
        1.0,
      ]);
      expect((mtoon['shadeColorFactor'] as List).first, closeTo(srgbToLinear(0.8), 1e-6));
      expect(materials[1]['alphaMode'], 'BLEND');
      expect((materials[1]['pbrMetallicRoughness'] as Map).containsKey('baseColorTexture'), false);
      expect(json['images'], hasLength(1));

      // 第一段网格：顶点按第一次出现的顺序，三角形倒过来（0, 2, 1）。
      final prim = ((json['meshes'] as List).first['primitives'] as List).first as Map;
      final attrs = prim['attributes'] as Map;
      final pos = _floats(conv.glb, json, attrs['POSITION'] as int);
      expect(pos.sublist(3, 6), [0.0, closeTo(0.08, 1e-6), 0.0], reason: '第二个是原来的 2 号顶点');
      expect(pos[8], closeTo(-0.04, 1e-6), reason: '原来的 1 号顶点 z=0.5 取反');
      final normals = _floats(conv.glb, json, attrs['NORMAL'] as int);
      expect(normals.sublist(0, 3), [0.0, 0.0, 1.0]);
      final joints = _ints(conv.glb, json, attrs['JOINTS_0'] as int);
      final weights = _floats(conv.glb, json, attrs['WEIGHTS_0'] as int);
      // 原 1 号顶点（BDEF2：5、6，0.3）排第三。
      expect(joints.sublist(8, 10), [5, 6]);
      expect(weights[8], closeTo(0.3, 1e-6));
      // 原 2 号顶点（BDEF4：1 0.2 + 2 0.3 + 1 0.1）合并成 1 0.3、2 0.3，再归一。
      expect(joints.sublist(4, 6), [1, 2]);
      expect(weights.sublist(4, 6), [closeTo(0.5, 1e-6), closeTo(0.5, 1e-6)]);
      expect(_ints(conv.glb, json, prim['indices'] as int), [0, 1, 2, 1, 3, 2]);

      // 逆绑定矩阵：平移到骨骼位置的反方向。
      final ibm = _floats(
        conv.glb,
        json,
        (json['skins'] as List).first['inverseBindMatrices'] as int,
      );
      expect(ibm[5 * 16 + 13], closeTo(-9 * pmxScale, 1e-6));

      // 摆姿势能选的：IK、跟物理、看不见的都不列。
      final posable = [
        for (final (i, b) in conv.bones.indexed)
          if (b.posable) i,
      ];
      expect(posable, containsAll([0, 1, 3, 5, 17, 18]));
      expect(posable, isNot(contains(19)));
      expect(posable, isNot(contains(20)));
      expect(posable, isNot(contains(21)));
    });

    test('标准骨骼不全时补空节点，照样能读', () {
      final model = parsePmx(_pmx());
      final renamed = PmxModel(
        name: model.name,
        positions: model.positions,
        normals: model.normals,
        uvs: model.uvs,
        joints: model.joints,
        weights: model.weights,
        indices: model.indices,
        textures: model.textures,
        materials: model.materials,
        bones: [
          for (final b in model.bones)
            PmxBone(
              name: b.name == '頭' ? 'head' : b.name,
              nameEn: b.nameEn,
              position: b.position,
              parent: b.parent,
              layer: b.layer,
              flags: b.flags,
            ),
        ],
        physicsBones: model.physicsBones,
      );
      final conv = buildPmxGlb(renamed, const [null, null]);
      expect(conv.humanoidComplete, false);
      final doc = VrmDocument.fromGltfJson(_glbJson(conv.glb));
      expect(doc.humanBones[VrmHumanBone.head], greaterThan(_bones.length));
    });

    test('付与：眼睛跟着「両目」转一半，D 骨骼跟着腿转', () {
      final conv = buildPmxGlb(parsePmx(_pmx()), const [null, null]);
      final rest = [for (var i = 0; i < _bones.length; i++) Matrix4.translationValues(0, 1, 0)];
      final turn = Quaternion.axisAngle(Vector3(0, 1, 0), 0.8);
      final locals = pmxLocalTransforms(conv.bones, rest, {
        17: BonePose(rotation: turn),
        5: BonePose(rotation: Quaternion.axisAngle(Vector3(1, 0, 0), -0.5)),
      });
      double angleY(Matrix4 m) => math.atan2(m.entry(0, 2), m.entry(0, 0));
      expect(angleY(locals[17]!), closeTo(0.8, 1e-5));
      expect(angleY(locals[18]!), closeTo(0.4, 1e-5));
      expect(locals[18]!.getTranslation(), Vector3(0, 1, 0));
      expect(
        Matrix3.copy(locals[21]!.getRotation()).relativeError(locals[5]!.getRotation()),
        lessThan(1e-5),
      );
      expect(locals[3], isNull, reason: '没动的骨骼保持原样');
    });
  });

  group('PMX 贴图', () {
    test('TGA：24 位从下往上、32 位 RLE 从上往下', () {
      // 2×2，24 位，下面一行先存：下排红、绿，上排蓝、白。
      final raw = Uint8List.fromList([
        0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 2, 0, 24, 0, //
        0, 0, 255, 0, 255, 0, //
        255, 0, 0, 255, 255, 255,
      ]);
      final a = decodeTga(raw)!;
      expect(a.width, 2);
      expect(a.rgba.sublist(0, 4), [0, 0, 255, 255], reason: '左上是蓝');
      expect(a.rgba.sublist(8, 12), [255, 0, 0, 255], reason: '左下是红');

      // 2×2，32 位 RLE，从上往下：3 个半透明灰 + 1 个全透明。
      final rle = Uint8List.fromList([
        0, 0, 10, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 2, 0, 32, 0x28, //
        0x82, 50, 60, 70, 128, //
        0x00, 1, 2, 3, 0,
      ]);
      final b = decodeTga(rle)!;
      expect(b.rgba.sublist(0, 4), [70, 60, 50, 128]);
      expect(b.rgba.sublist(12, 16), [3, 2, 1, 0]);
      expect(classifyAlpha(b.rgba), PmxAlpha.soft);
    });

    test('透明度分三种；toon 取最底下一行', () {
      Uint8List image(List<int> alphas) => Uint8List.fromList([
        for (final a in alphas) ...[10, 20, 30, a],
      ]);
      expect(classifyAlpha(image(List.filled(100, 255))), PmxAlpha.none);
      expect(
        classifyAlpha(image([...List.filled(50, 255), ...List.filled(50, 0)])),
        PmxAlpha.binary,
      );
      expect(
        classifyAlpha(image([...List.filled(50, 255), ...List.filled(50, 120)])),
        PmxAlpha.soft,
      );
      final toon = Uint8List.fromList([
        ...List.filled(8, 255), // 上面一行白
        200, 100, 50, 255, 200, 100, 50, 255, // 下面一行
      ]);
      expect(toonShadowOf(toon, 2, 2), [200 / 255, 100 / 255, 50 / 255]);
    });

    test('路径统一', () {
      expect(normalizeResourcePath(r'.\Tex\..\tex\Body.PNG'), 'tex/body.png');
      final picked = pickModelFromArchive({
        'pack/Model.pmx': Uint8List(2),
        'pack/Tex/A.PNG': Uint8List(3),
        'readme.txt': Uint8List(1),
      })!;
      expect(picked.format, Model3DFormat.pmx);
      expect(picked.resources.keys, ['tex/a.png']);
    });
  });

  group('VRM 0.x', () {
    Uint8List vrm0() {
      const required = [
        'hips', 'spine', 'head', 'leftUpperLeg', 'leftLowerLeg', 'leftFoot', //
        'rightUpperLeg', 'rightLowerLeg', 'rightFoot', 'leftUpperArm', 'leftLowerArm',
        'leftHand', 'rightUpperArm', 'rightLowerArm', 'rightHand',
        'leftThumbProximal', 'leftThumbIntermediate', 'leftThumbDistal',
      ];
      final json = {
        'asset': {'version': '2.0'},
        'extensionsUsed': ['KHR_materials_unlit', 'VRM'],
        'scene': 0,
        'scenes': [
          {
            'nodes': [0, 1],
          },
        ],
        'nodes': [
          for (final (i, n) in required.indexed) {'name': n, if (i == 0) 'children': <int>[]},
        ],
        'materials': [
          {
            'name': 'body',
            'pbrMetallicRoughness': {
              'baseColorFactor': [1, 1, 1, 1],
            },
            'extensions': {'KHR_materials_unlit': <String, dynamic>{}},
          },
        ],
        'extensions': {
          'VRM': {
            'meta': {'title': 'T', 'author': 'A', 'version': '1'},
            'humanoid': {
              'humanBones': [
                for (final (i, n) in required.indexed) {'bone': n, 'node': i},
              ],
            },
            'materialProperties': [
              {
                'name': 'body',
                'shader': 'VRM/MToon',
                'keywordMap': {'_ALPHATEST_ON': true},
                'floatProperties': {
                  '_BlendMode': 1,
                  '_Cutoff': 0.3,
                  '_CullMode': 0,
                  '_ShadeShift': -0.5,
                  '_ShadeToony': 0.9,
                  '_OutlineWidthMode': 1,
                  '_OutlineWidth': 0.05,
                  '_OutlineColorMode': 1,
                  '_OutlineLightingMix': 0.5,
                },
                'vectorProperties': {
                  '_Color': [1, 0.5, 0.5, 1],
                  '_ShadeColor': [0.5, 0.5, 0.5, 1],
                },
                'textureProperties': {'_MainTex': 0, '_ShadeTexture': 0},
              },
            ],
          },
        },
      };
      return writeGlb(json, null);
    }

    test('改写成 1.0：骨骼、朝向、MToon 参数', () {
      final out = convertVrm0(vrm0())!;
      final json = _glbJson(out);
      final doc = VrmDocument.fromGltfJson(json);
      expect(doc.humanBones[VrmHumanBone.leftThumbMetacarpal], 15, reason: '0.x 的拇指近节是 1.0 的掌骨');
      expect(doc.humanBones[VrmHumanBone.leftThumbProximal], 16);
      expect(doc.humanBones[VrmHumanBone.leftThumbDistal], 17);
      expect(json['extensionsUsed'], isNot(contains('VRM')));
      expect((json['extensions'] as Map).containsKey('VRM'), false);
      // 场景根包一层转 180°。
      final nodes = json['nodes'] as List;
      final root = nodes[(json['scenes'] as List).first['nodes'].first as int] as Map;
      expect(root['rotation'], [0.0, 1.0, 0.0, 0.0]);
      expect(root['children'], [0, 1]);

      final m = (json['materials'] as List).first as Map;
      expect(m['alphaMode'], 'MASK');
      expect(m['alphaCutoff'], 0.3);
      expect(m['doubleSided'], true);
      final base = ((m['pbrMetallicRoughness'] as Map)['baseColorFactor'] as List).cast<double>();
      expect(base[1], closeTo(srgbToLinear(0.5), 1e-9));
      expect((m['pbrMetallicRoughness'] as Map)['baseColorTexture'], {'index': 0});
      final mtoon = (m['extensions'] as Map)['VRMC_materials_mtoon'] as Map;
      expect((mtoon['shadeColorFactor'] as List).first, closeTo(srgbToLinear(0.5), 1e-9));
      // 0.x：从 shift 渐变到 lerp(1, shift, toony)；1.0 要在同样的 N·L 处渐变。
      final t = mtoon['shadingToonyFactor'] as double, s = mtoon['shadingShiftFactor'] as double;
      expect(-1 + t - s, closeTo(-0.5, 1e-9));
      expect(1 - t - s, closeTo(1 - 0.9 + 0.9 * -0.5, 1e-9));
      expect(mtoon['outlineWidthMode'], 'worldCoordinates');
      expect(mtoon['outlineWidthFactor'], closeTo(0.0005, 1e-12));
      expect(mtoon['outlineLightingMixFactor'], 0.5);
    });

    test('不是 0.x 的返回 null', () {
      expect(
        convertVrm0(
          writeGlb({
            'asset': {'version': '2.0'},
          }, null),
        ),
        isNull,
      );
    });
  });

  test('骨骼显示名', () {
    expect(boneLabel('leftUpperArm'), '左上臂');
    expect(boneLabel('hips'), '臀部');
    expect(boneLabel('rightThumbMetacarpal'), '右拇指1');
    expect(boneLabel('leftIndexDistal'), '左食指3');
    expect(boneLabel('12:左ひじ'), '左ひじ');
  });

  testWidgets('导入 PMX：从它旁边的文件夹读贴图', (tester) async {
    final dir = await tester.runAsync(() => Directory.systemTemp.createTemp('esora_pmx'));
    try {
      final pmxFile = File('${dir!.path}/m.pmx');
      await tester.runAsync(() async {
        await Directory('${dir.path}/Tex').create();
        await File('${dir.path}/Tex/body.png').writeAsBytes([1, 2, 3]);
        await pmxFile.writeAsBytes(_pmx());
      });
      final engine = FakeEngine();
      final doc = CanvasDocument(400, 300)
        ..addLayer(save: false)
        ..clearHistory();
      final ed = Model3DEditor(engineFactory: () => engine, onMessage: (_) {})..doc = doc;
      doc.addListener(ed.documentChanged);
      doc.addLayer(model3d: Model3DLayer());
      for (var i = 0; i < 5; i++) {
        await tester.pump();
      }
      await tester.runAsync(
        () => ed.importFiles([Model3DFile('m.pmx', pmxFile.readAsBytesSync(), path: pmxFile.path)]),
      );
      await tester.pump();
      final source = ed.state!.models.single.source;
      expect(source.format, Model3DFormat.pmx);
      expect(source.name, 'm');
      expect(source.resources.keys, ['tex/body.png'], reason: 'tex/eye.tga 不存在就不带');
      ed.dispose();
    } finally {
      await tester.runAsync(() => dir!.delete(recursive: true));
    }
  });
}
