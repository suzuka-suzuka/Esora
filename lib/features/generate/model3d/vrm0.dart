// VRM 0.x 改写成 VRM 1.0（只改 JSON，二进制块原样），再交给 flutter_vrm 读：
// 人形骨骼名、卡通材质（MToon 0.x 参数换成 1.0 的）、朝向（0.x 面朝 -Z，1.0 面朝 +Z）。
import 'dart:typed_data';

import 'package:flutter_vrm/flutter_vrm.dart' show GlbContainer;

import 'gltf_writer.dart';

/// [bytes] 是 VRM 0.x 时返回改写成 1.0 的 .vrm，否则返回 null。
Uint8List? convertVrm0(Uint8List bytes) {
  final glb = GlbContainer.parse(bytes);
  final json = glb.json;
  final ext = json['extensions'] as Map<String, dynamic>?;
  final vrm = ext?['VRM'] as Map<String, dynamic>?;
  if (ext == null || vrm == null || ext.containsKey('VRMC_vrm')) return null;

  // 人形骨骼：名字基本一样，只有拇指三节在 1.0 里往前挪了一格。
  final bones = <String, dynamic>{};
  final humanoid = vrm['humanoid'] as Map<String, dynamic>? ?? const {};
  for (final b in (humanoid['humanBones'] as List? ?? const []).cast<Map<String, dynamic>>()) {
    final name = b['bone'] as String?;
    final node = b['node'] as int?;
    if (name == null || node == null || node < 0) continue;
    bones[_thumbRename[name] ?? name] = {'node': node};
  }

  final meta = vrm['meta'] as Map<String, dynamic>? ?? const {};
  ext.remove('VRM');
  ext['VRMC_vrm'] = {
    'specVersion': '1.0',
    'meta': {
      'name': meta['title'] ?? 'VRM 0.x',
      'version': meta['version'] ?? '',
      'authors': [meta['author'] ?? 'unknown'],
      'licenseUrl': 'https://vrm.dev/licenses/1.0/',
    },
    'humanoid': {'humanBones': bones},
  };

  // 材质：VRM/MToon 换成 VRMC_materials_mtoon；其他（Unlit 之类）保持 glTF 原样。
  final materials = (json['materials'] as List? ?? const []).cast<Map<String, dynamic>>();
  final props = (vrm['materialProperties'] as List? ?? const []).cast<Map<String, dynamic>>();
  var anyMToon = false;
  for (final (i, p) in props.indexed) {
    if (p['shader'] != 'VRM/MToon') continue;
    final gm =
        materials.where((m) => m['name'] != null && m['name'] == p['name']).firstOrNull ??
        (i < materials.length ? materials[i] : null);
    if (gm == null) continue;
    _toMToon10(p, gm);
    anyMToon = true;
  }

  // 0.x 面朝 -Z，1.0 面朝 +Z：在场景根上包一层转 180°。
  final scenes = (json['scenes'] as List? ?? const []).cast<Map<String, dynamic>>();
  final nodes = (json['nodes'] as List?) ?? (json['nodes'] = <dynamic>[]);
  if (scenes.isNotEmpty) {
    final scene = scenes[json['scene'] as int? ?? 0];
    nodes.add({
      'name': 'vrm0_turn',
      'rotation': [0.0, 1.0, 0.0, 0.0],
      'children': List<int>.from(scene['nodes'] as List? ?? const []),
    });
    scene['nodes'] = [nodes.length - 1];
  }

  final used = [
    for (final e in (json['extensionsUsed'] as List? ?? const []).cast<String>())
      if (e != 'VRM') e,
    'VRMC_vrm',
    if (anyMToon) 'VRMC_materials_mtoon',
  ];
  json['extensionsUsed'] = used;
  return writeGlb(json, glb.binary);
}

const _thumbRename = {
  'leftThumbProximal': 'leftThumbMetacarpal',
  'leftThumbIntermediate': 'leftThumbProximal',
  'rightThumbProximal': 'rightThumbMetacarpal',
  'rightThumbIntermediate': 'rightThumbProximal',
};

/// MToon 0.x 的参数（Unity 材质属性）换成 VRMC_materials_mtoon，写进 glTF 材质 [gm]。
void _toMToon10(Map<String, dynamic> p, Map<String, dynamic> gm) {
  final f = (p['floatProperties'] as Map? ?? const {}).cast<String, dynamic>();
  final v = (p['vectorProperties'] as Map? ?? const {}).cast<String, dynamic>();
  final t = (p['textureProperties'] as Map? ?? const {}).cast<String, dynamic>();
  final kw = (p['keywordMap'] as Map? ?? const {}).cast<String, dynamic>();
  double float(String k, double d) => (f[k] as num?)?.toDouble() ?? d;
  // 0.x 的颜色是 sRGB，1.0 是线性。
  List<double> color(String k, List<double> d, {bool alpha = false}) {
    final raw = (v[k] as List?)?.cast<num>() ?? d;
    return [
      for (var i = 0; i < (alpha ? 4 : 3); i++)
        i == 3
            ? (i < raw.length ? raw[i].toDouble() : 1.0)
            : srgbToLinear((i < raw.length ? raw[i].toDouble() : 1.0).clamp(0, 1)),
    ];
  }

  Map<String, dynamic>? tex(String k) {
    final index = t[k] as int?;
    return index == null ? null : {'index': index};
  }

  final blendMode = float('_BlendMode', 0).round();
  final transparent = kw['_ALPHABLEND_ON'] == true || blendMode >= 2;
  final cutout = kw['_ALPHATEST_ON'] == true || blendMode == 1;
  final alphaMode = transparent ? 'BLEND' : (cutout ? 'MASK' : 'OPAQUE');
  gm['alphaMode'] = alphaMode;
  if (alphaMode == 'MASK') gm['alphaCutoff'] = float('_Cutoff', 0.5);
  gm['doubleSided'] = float('_CullMode', 2).round() == 0;

  final pbr = (gm['pbrMetallicRoughness'] as Map<String, dynamic>?) ?? <String, dynamic>{};
  gm['pbrMetallicRoughness'] = pbr;
  pbr['baseColorFactor'] = color('_Color', const [1, 1, 1, 1], alpha: true);
  final main = tex('_MainTex');
  if (main != null) {
    final st = (v['_MainTex'] as List?)?.cast<num>();
    if (st != null && st.length == 4 && (st[0] != 0 || st[1] != 0 || st[2] != 1 || st[3] != 1)) {
      main['extensions'] = {
        'KHR_texture_transform': {
          'offset': [st[0].toDouble(), st[1].toDouble()],
          'scale': [st[2].toDouble(), st[3].toDouble()],
        },
      };
    }
    pbr['baseColorTexture'] = main;
  }
  final emission = color('_EmissionColor', const [0, 0, 0]);
  if (emission.any((c) => c > 0)) gm['emissiveFactor'] = emission;
  final emissionMap = tex('_EmissionMap');
  if (emissionMap != null) gm['emissiveTexture'] = emissionMap;
  final bump = tex('_BumpMap');
  if (bump != null) gm['normalTexture'] = {...bump, 'scale': float('_BumpScale', 1)};

  // 明暗交界：0.x 从 shift 渐变到 lerp(1, shift, toony)，1.0 是 linearstep(-1+T, 1-T, N·L+S)。
  final s = float('_ShadeShift', 0), toony = float('_ShadeToony', 0.9);
  final shadingToony = ((1 + toony + s - toony * s) / 2).clamp(0.0, 1.0);
  final shadingShift = -(1 + s - toony + toony * s) / 2;
  final outlineMode = switch (float('_OutlineWidthMode', 0).round()) {
    1 => 'worldCoordinates',
    2 => 'screenCoordinates',
    _ => 'none',
  };
  final mtoon = <String, dynamic>{
    'specVersion': '1.0',
    'transparentWithZWrite': blendMode == 3 || (transparent && float('_ZWrite', 0) == 1),
    'shadeColorFactor': color('_ShadeColor', const [0.97, 0.81, 0.86]),
    'shadeMultiplyTexture': ?tex('_ShadeTexture'),
    'shadingToonyFactor': shadingToony,
    'shadingShiftFactor': shadingShift,
    'giEqualizationFactor': (1 - float('_IndirectLightIntensity', 0.1)).clamp(0.0, 1.0),
    'matcapTexture': ?tex('_SphereAdd'),
    'matcapFactor': [1.0, 1.0, 1.0],
    'parametricRimColorFactor': color('_RimColor', const [0, 0, 0]),
    'rimMultiplyTexture': ?tex('_RimTexture'),
    'rimLightingMixFactor': float('_RimLightingMix', 0),
    'parametricRimFresnelPowerFactor': float('_RimFresnelPower', 1),
    'parametricRimLiftFactor': float('_RimLift', 0),
    'outlineWidthMode': outlineMode,
    // 0.x 的描边宽度单位是厘米（屏幕模式是屏幕高的百分比）。
    'outlineWidthFactor': float('_OutlineWidth', 0) * 0.01,
    'outlineWidthMultiplyTexture': ?tex('_OutlineWidthTexture'),
    'outlineColorFactor': color('_OutlineColor', const [0, 0, 0]),
    'outlineLightingMixFactor': float('_OutlineColorMode', 0).round() == 1
        ? float('_OutlineLightingMix', 1)
        : 0.0,
  };
  final exts = (gm['extensions'] as Map<String, dynamic>?) ?? <String, dynamic>{};
  exts['VRMC_materials_mtoon'] = mtoon;
  gm['extensions'] = exts;
}
