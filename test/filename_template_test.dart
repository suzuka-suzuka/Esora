import 'package:esora/core/filename_template.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final meta = FilenameMeta(
    prompt: '1girl, solo, long hair, smile',
    seed: 42,
    date: DateTime(2026, 8, 21, 9, 30, 5),
    model: 'nai-diffusion-5-full',
    modelName: 'V5 Full',
    width: 832,
    height: 1216,
    index: 1,
    type: 'inpaint',
    characters: const [
      (name: null, prompt: 'girl, red hair'),
      (name: null, prompt: 'boy, glasses'),
      (name: 'Alice', prompt: 'girl'),
      (name: null, prompt: 'cat'),
    ],
  );

  test('官网默认模板和各个标记', () {
    expect(renderFilename(defaultFilenameTemplate, meta), '1girl, solo, long hair, smile s-42');
    expect(
      renderFilename('{date}_{time}_{modelname}_{resolution}_{index|pad:3}_{type}', meta),
      '2026-08-21_09-30-05_V5 Full_832x1216_002_inpaint',
    );
  });

  test('过滤器：截取、标签、前后缀、大小写；没值时前后缀跳过', () {
    expect(renderFilename('{prompt|tags:2}', meta), '1girl, solo');
    expect(renderFilename('{prompt|tags:-1|upper}', meta), 'SMILE');
    expect(renderFilename('{prompt|first:5}', meta), '1girl');
    expect(renderFilename('{prompt|words:-1}', meta), 'smile');
    expect(renderFilename('a{type|pre:-}', const FilenameMeta()), 'a');
    expect(renderFilename('{{seed}', meta), '{seed}');
  });

  test('角色：默认最多 3 个，跳过 girl / boy，用 + 连；角色过滤器要在前面', () {
    expect(renderFilename('{characters}', meta), 'red hair+glasses+Alice');
    expect(renderFilename('{characters|max:2|join:&|upper}', meta), 'RED HAIR&GLASSES');
    expect(renderFilename('{characters|at:4}', meta), 'cat');
    expect(renderFilename('{characters|at:1|full}', meta), 'girl, red hair');
    expect(
      () => renderFilename('{characters|upper|max:2}', meta),
      throwsA(isA<FilenameTemplateError>()),
    );
  });

  test('写错的模板报错；非法字符换成 _；太长截到 180 个字', () {
    expect(() => validateFilenameTemplate('{nope}'), throwsA(isA<FilenameTemplateError>()));
    expect(() => validateFilenameTemplate('{seed|first}'), throwsA(isA<FilenameTemplateError>()));
    expect(() => validateFilenameTemplate('{seed|max:2}'), throwsA(isA<FilenameTemplateError>()));
    expect(() => validateFilenameTemplate('{seed'), throwsA(isA<FilenameTemplateError>()));
    expect(renderFilename('a:b/c', meta), 'a_b_c');
    expect(renderFilename('{prompt|first:500}', FilenameMeta(prompt: 'x' * 300)).length, 180);
    expect(defaultDownloadName('a/b?', 7), 'a_b_ s-7');
  });
}
