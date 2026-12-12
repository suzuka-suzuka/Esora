// 官网的「页面布局」：生图页由几列（面板 / 舞台）组成，每列里放元素、分组、行、标签页。
// 格式和官网一样（schemaVersion 1），导出的文件可以互相导入。五套内置布局照抄官网，
// 只是顶栏多了我们的重置按钮，重新排过（官网的标志我们放白色的程序图标）。
import 'dart:convert';

/// 布局里的一个节点。
sealed class LayoutNode {
  Map<String, Object?> toJson();

  LayoutNode copy() => LayoutNode.fromJson(toJson())!;

  static LayoutNode? fromJson(Object? json) {
    if (json is! Map) return null;
    final m = json.cast<String, Object?>();
    return switch (m['kind']) {
      'element' => LayoutElement.fromJson(m),
      'group' => LayoutGroup.fromJson(m),
      'row' => LayoutRow.fromJson(m),
      'tabs' => LayoutTabs.fromJson(m),
      _ => null,
    };
  }
}

List<LayoutNode> _nodes(Object? list) => [
  if (list is List)
    for (final e in list) ?LayoutNode.fromJson(e),
];

num? _num(Object? v) => v is num ? v : null;
bool _bool(Object? v) => v == true;
String? _str(Object? v) => v is String ? v : null;

Map<String, Object?> _clean(Map<String, Object?> m) => {
  for (final e in m.entries)
    if (e.value != null && e.value != false) e.key: e.value,
};

/// 一个元素，比如提示词框、生成按钮。[flex] 只在行里有用：0 按内容宽，1 起占剩下的宽度。
class LayoutElement extends LayoutNode {
  LayoutElement(this.id, {this.flex, Map<String, Object?>? options}) : options = options ?? {};

  factory LayoutElement.fromJson(Map<String, Object?> m) => LayoutElement(
    _str(m['id']) ?? '',
    flex: _num(m['flex']),
    options: (m['options'] as Map?)?.cast<String, Object?>(),
  );

  String id;
  num? flex;
  Map<String, Object?> options;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'element',
    'id': id,
    'flex': ?flex,
    if (options.isNotEmpty) 'options': options,
  };
}

/// 分组：可以有标题（官网叫 Section）、可以折叠、可以滚动。
class LayoutGroup extends LayoutNode {
  LayoutGroup({
    List<LayoutNode>? items,
    this.title,
    this.inset = false,
    this.gap,
    this.scroll = false,
    this.collapsible = false,
    this.collapsed = false,
    this.inline = false,
    this.summaryRows,
    this.headerElement,
    this.background,
    this.height,
    this.minHeight,
    this.maxHeight,
    this.dragTop = false,
    this.dragBottom = false,
    this.className,
    this.flex,
  }) : items = items ?? [];

  factory LayoutGroup.fromJson(Map<String, Object?> m) => LayoutGroup(
    items: _nodes(m['items']),
    title: _str(m['title']),
    inset: _bool(m['inset']),
    gap: _num(m['gap']),
    scroll: _bool(m['scroll']),
    collapsible: _bool(m['collapsible']),
    collapsed: _bool(m['collapsed']),
    inline: _bool(m['inline']),
    summaryRows: m['summaryRows'] is List
        ? [
            for (final r in m['summaryRows'] as List)
              if (r is List) [for (final x in r) '$x'],
          ]
        : null,
    headerElement: _str(m['headerElement']),
    background: _str(m['background']),
    height: _num(m['height']),
    minHeight: _num(m['minHeight']),
    maxHeight: _num(m['maxHeight']),
    dragTop: _bool(m['dragTop']),
    dragBottom: _bool(m['dragBottom']),
    className: _str(m['className']),
    flex: _num(m['flex']),
  );

  List<LayoutNode> items;
  String? title;
  bool inset;
  num? gap;
  bool scroll;
  bool collapsible;
  bool collapsed;
  bool inline;
  List<List<String>>? summaryRows;
  String? headerElement;
  String? background;
  num? height;
  num? minHeight;
  num? maxHeight;
  bool dragTop;
  bool dragBottom;
  String? className;
  num? flex;

  @override
  Map<String, Object?> toJson() => _clean({
    'kind': 'group',
    'title': title,
    'className': className,
    'scroll': scroll,
    'inset': inset,
    'gap': gap,
    'collapsible': collapsible,
    'collapsed': collapsed,
    'inline': inline,
    'summaryRows': summaryRows,
    'headerElement': headerElement,
    'background': background,
    'height': height,
    'minHeight': minHeight,
    'maxHeight': maxHeight,
    'dragTop': dragTop,
    'dragBottom': dragBottom,
    'flex': flex,
    'items': [for (final i in items) i.toJson()],
  });
}

/// 行：把元素左右排开。[bar] 是顶上导航条那种样式。
class LayoutRow extends LayoutNode {
  LayoutRow({
    List<LayoutNode>? items,
    this.gap,
    this.justify,
    this.align,
    this.bar = false,
    this.className,
  }) : items = items ?? [];

  factory LayoutRow.fromJson(Map<String, Object?> m) => LayoutRow(
    items: _nodes(m['items']),
    gap: _num(m['gap']),
    justify: _str(m['justify']),
    align: _str(m['align']),
    bar: _bool(m['bar']),
    className: _str(m['className']),
  );

  List<LayoutNode> items;
  num? gap;

  /// start / center / end / space-between
  String? justify;

  /// top / center / bottom
  String? align;
  bool bar;
  String? className;

  @override
  Map<String, Object?> toJson() => _clean({
    'kind': 'row',
    'className': className,
    'bar': bar,
    'justify': justify,
    'align': align,
    'gap': gap,
    'items': [for (final i in items) i.toJson()],
  });
}

class LayoutTab {
  LayoutTab({required this.title, this.icon, List<LayoutNode>? items}) : items = items ?? [];

  factory LayoutTab.fromJson(Map<String, Object?> m) =>
      LayoutTab(title: _str(m['title']) ?? '', icon: _str(m['icon']), items: _nodes(m['items']));

  String title;
  String? icon;
  List<LayoutNode> items;

  Map<String, Object?> toJson() => {
    'title': title,
    'icon': ?icon,
    'items': [for (final i in items) i.toJson()],
  };
}

/// 标签页：一次只显示其中一页。
class LayoutTabs extends LayoutNode {
  LayoutTabs({required this.id, List<LayoutTab>? tabs}) : tabs = tabs ?? [];

  factory LayoutTabs.fromJson(Map<String, Object?> m) => LayoutTabs(
    id: _str(m['id']) ?? 'tabs',
    tabs: [
      if (m['tabs'] is List)
        for (final t in m['tabs'] as List)
          if (t is Map) LayoutTab.fromJson(t.cast()),
    ],
  );

  String id;
  List<LayoutTab> tabs;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'tabs',
    'id': id,
    'tabs': [for (final t in tabs) t.toJson()],
  };
}

/// 页面上的一列：面板（参数、历史这些）或舞台（放图片区）。
sealed class LayoutColumn {
  LayoutColumn(this.items);

  List<LayoutNode> items;

  Map<String, Object?> toJson();

  static LayoutColumn? fromJson(Object? json) {
    if (json is! Map) return null;
    final m = json.cast<String, Object?>();
    return switch (m['kind']) {
      'panel' => LayoutPanel.fromJson(m),
      'stage' => LayoutStage(_nodes(m['items'])),
      _ => null,
    };
  }
}

class LayoutPanel extends LayoutColumn {
  LayoutPanel({
    required this.id,
    List<LayoutNode>? items,
    this.name,
    this.icon,
    this.width = 320,
    this.minWidth,
    this.maxWidth,
    this.collapsible = false,
    this.collapseStyle,
    this.shrinkPriority,
  }) : super(items ?? []);

  factory LayoutPanel.fromJson(Map<String, Object?> m) => LayoutPanel(
    id: _str(m['id']) ?? 'panel',
    items: _nodes(m['items']),
    name: _str(m['name']),
    icon: _str(m['icon']),
    width: _num(m['width']) ?? 320,
    minWidth: _num(m['minWidth']),
    maxWidth: _num(m['maxWidth']),
    collapsible: _bool(m['collapsible']),
    collapseStyle: _str(m['collapseStyle']),
    shrinkPriority: _num(m['shrinkPriority']),
  );

  String id;
  String? name;
  String? icon;
  num width;
  num? minWidth;
  num? maxWidth;
  bool collapsible;

  /// icon（收成角上的小图标）或 rail（收成一条窄边，默认）。
  String? collapseStyle;

  /// 窗口不够宽时先缩数字大的。
  num? shrinkPriority;

  @override
  Map<String, Object?> toJson() => _clean({
    'kind': 'panel',
    'id': id,
    'name': name,
    'icon': icon,
    'width': width,
    'minWidth': minWidth,
    'maxWidth': maxWidth,
    'collapsible': collapsible,
    'collapseStyle': collapseStyle,
    'shrinkPriority': shrinkPriority,
    'items': [for (final i in items) i.toJson()],
  });
}

class LayoutStage extends LayoutColumn {
  LayoutStage(super.items);

  @override
  Map<String, Object?> toJson() => {
    'kind': 'stage',
    'items': [for (final i in items) i.toJson()],
  };
}

class PageLayout {
  PageLayout({required this.id, required this.name, required this.columns, this.builtIn = false});

  factory PageLayout.fromJson(Map<String, Object?> m) => PageLayout(
    id: _str(m['id']) ?? 'custom',
    name: _str(m['name']) ?? '自定义',
    builtIn: _bool(m['builtIn']),
    columns: [
      if (m['columns'] is List)
        for (final c in m['columns'] as List) ?LayoutColumn.fromJson(c),
    ],
  );

  String id;
  String name;
  bool builtIn;
  List<LayoutColumn> columns;

  Map<String, Object?> toJson() => {
    'schemaVersion': 1,
    'id': id,
    'name': name,
    if (builtIn) 'builtIn': true,
    'columns': [for (final c in columns) c.toJson()],
  };

  PageLayout copy() =>
      PageLayout.fromJson(jsonDecode(jsonEncode(toJson())) as Map<String, Object?>);

  /// 放进布局里的所有元素（含分组标题上的）。
  List<String> get placedElements {
    final out = <String>[];
    void walk(List<LayoutNode> items) {
      for (final n in items) {
        switch (n) {
          case LayoutElement e:
            out.add(e.id);
          case LayoutRow r:
            walk(r.items);
          case LayoutGroup g:
            if (g.headerElement != null) out.add(g.headerElement!);
            walk(g.items);
          case LayoutTabs t:
            for (final tab in t.tabs) {
              walk(tab.items);
            }
        }
      }
    }

    for (final c in columns) {
      walk(c.items);
    }
    return out;
  }
}

// ------------------------------------------------------------ 元素目录

enum ElementCategory {
  navigation('导航'),
  prompt('提示词'),
  inputs('参考图'),
  settings('设置'),
  output('输出'),
  layout('布局');

  const ElementCategory(this.label);

  final String label;
}

/// 官网元素目录里的一项（名字和说明照官网译）。
class ElementInfo {
  const ElementInfo(
    this.id,
    this.name,
    this.description,
    this.category, {
    this.singleton = true,
    this.required = false,
    this.headerCapable = false,
    this.placement,
    this.contentSized = false,
    this.hiddenInPalette = false,
    this.options = const [],
  });

  final String id;
  final String name;
  final String description;
  final ElementCategory category;

  /// 只能放一个（分隔线、留白可以放好几个）。
  final bool singleton;

  /// 必须留在布局里。
  final bool required;

  /// 能放进分组的标题栏。
  final bool headerCapable;

  /// stageTop：必须直接放在舞台里；collapsiblePanel：只能放在可折叠的面板里。
  final String? placement;

  /// 在行里按内容宽度排。
  final bool contentSized;
  final bool hiddenInPalette;
  final List<ElementOption> options;
}

class ElementOption {
  const ElementOption(this.key, this.label, this.choices, this.defaultValue);

  final String key;
  final String label;
  final Map<String, String> choices;
  final String defaultValue;
}

const layoutElements = <ElementInfo>[
  ElementInfo(
    'nav-back',
    '返回按钮',
    '程序图标，点了取消选中当前的图。',
    ElementCategory.navigation,
    contentSized: true,
    headerCapable: true,
  ),
  ElementInfo(
    'reset-inputs',
    '重置按钮',
    '一键清空正面和负面提示词、角色提示词、基础图、Vibe 和精准参考，清完能撤销。',
    ElementCategory.navigation,
    contentSized: true,
    headerCapable: true,
  ),
  ElementInfo(
    'anlas-balance',
    '点数',
    '显示订阅等级和剩余的点数。',
    ElementCategory.navigation,
    contentSized: true,
  ),
  ElementInfo(
    'nav-menu',
    '工具按钮',
    '导演工具和提示词片段的入口。',
    ElementCategory.navigation,
    contentSized: true,
    required: true,
    headerCapable: true,
    options: [
      ElementOption('direction', '打开方向', {'auto': '自动', 'down': '向下', 'up': '向上'}, 'auto'),
      ElementOption('anchor', '菜单宽度', {'auto': '自动', 'panel': '和面板一样宽', 'button': '浮动卡片'}, 'auto'),
    ],
  ),
  ElementInfo(
    'model',
    '模型',
    '单独的模型选择。大多数布局用的是「模型和模式」。',
    ElementCategory.settings,
    hiddenInPalette: true,
  ),
  ElementInfo('model-mode-row', '模型和模式', '选模型，有模式的模型还能选模式。', ElementCategory.settings),
  ElementInfo(
    'divider',
    '分隔线',
    '各部分之间的一条细线。在行里是竖线。',
    ElementCategory.layout,
    singleton: false,
    contentSized: true,
  ),
  ElementInfo(
    'spacer',
    '留白',
    '会撑开的空白，把两边的东西推开。',
    ElementCategory.layout,
    singleton: false,
    contentSized: true,
  ),
  ElementInfo(
    'panel-collapse',
    '收起面板按钮',
    '收起它所在的面板。只在可折叠的面板里有用，会代替面板自己的收起按钮。',
    ElementCategory.navigation,
    singleton: false,
    contentSized: true,
    headerCapable: true,
    placement: 'collapsiblePanel',
  ),
  ElementInfo('legacy-notice', '旧提示词提醒', '只在用了旧的提示词设置时显示的提醒。', ElementCategory.prompt),
  ElementInfo(
    'dev-tools',
    '开发者工具',
    '开发者用的控件，正式版里什么也不显示。',
    ElementCategory.settings,
    hiddenInPalette: true,
  ),
  ElementInfo('prompt', '提示词', '提示词和负面提示词。', ElementCategory.prompt, required: true),
  ElementInfo('import-image', '导入图片', '导入一张图或它的参数的卡片。', ElementCategory.inputs),
  ElementInfo('input-image', '基础图', '图生图和局部重绘用的基础图。', ElementCategory.inputs),
  ElementInfo('characters', '角色提示词', '每个角色单独的提示词（支持的模型才有）。', ElementCategory.prompt),
  ElementInfo('vibe-transfer', 'Vibe 参考', 'Vibe 参考图。', ElementCategory.inputs),
  ElementInfo('character-references', '精准参考', '精准参考图。', ElementCategory.inputs),
  ElementInfo('resolution', '分辨率', '图片尺寸和比例。', ElementCategory.settings),
  ElementInfo('image-count', '生成张数', '每次生成几张。', ElementCategory.settings),
  ElementInfo('steps', '步数', '采样步数。', ElementCategory.settings),
  ElementInfo('guidance', '提示词引导', '提示词引导的滑块。', ElementCategory.settings),
  ElementInfo('seed', '种子', '生成用的种子。', ElementCategory.settings),
  ElementInfo('sampler', '采样器', '采样方法。', ElementCategory.settings),
  ElementInfo('cfg-rescale', '引导重缩放', '提示词引导重缩放（支持的模型才有）。', ElementCategory.settings),
  ElementInfo('noise-schedule', '噪声调度', '噪声调度（支持的模型才有）。', ElementCategory.settings),
  ElementInfo('legacy-uc', '旧版负面提示词', '旧版负面提示词开关（支持的模型才有）。', ElementCategory.settings),
  ElementInfo(
    'ai-settings-reset',
    'AI 设置恢复默认',
    '把 AI 设置恢复成默认值。一般放在分组的标题栏里。',
    ElementCategory.settings,
    contentSized: true,
    headerCapable: true,
  ),
  ElementInfo('banner-stack', '提示条', '试用额度、Opus 免费额度条这类提示。', ElementCategory.output),
  ElementInfo('generate', '生成按钮', '生成按钮。', ElementCategory.output, required: true),
  ElementInfo(
    'results-viewer',
    '图片区',
    '生成的图和画布。必须直接放在舞台里。',
    ElementCategory.output,
    required: true,
    placement: 'stageTop',
  ),
  ElementInfo(
    'history',
    '历史',
    '生成历史。占满所在列或滚动分组剩下的高度，或者固定高度。在行里变成横条。',
    ElementCategory.output,
    options: [
      ElementOption('orientation', '方向', {
        'auto': '自动',
        'vertical': '竖向',
        'horizontal': '横向',
      }, 'auto'),
    ],
  ),
];

ElementInfo? elementInfo(String id) => layoutElements.where((e) => e.id == id).firstOrNull;

/// 官网内置布局里的文字是翻译键或英文，这里换成中文。用户自己写的原样显示。
String layoutText(String? text) => switch (text) {
  null => '',
  'image.settings' => '设置',
  'image.history' => '历史',
  'image.imageInputs' => '参考图',
  'image.imageSettings' => '图片设置',
  'image.aiSettings' => 'AI 设置',
  'image.advancedSettings' => '高级设置',
  'Nav + Settings' => '导航和设置',
  'History + Inputs' => '历史和参考图',
  'Prompt' => '提示词',
  'Image' => '图片',
  'Characters' => '角色',
  'Vibes' => 'Vibe',
  'References' => '精准参考',
  'Settings' => '设置',
  _ => text,
};

// ------------------------------------------------------------ 校验

/// 官网拖放、保存时的问题（dropProblems），[element] 是相关元素的 id。
class LayoutProblem {
  const LayoutProblem(this.code, [this.element]);

  final String code;
  final String? element;

  String get message {
    final name = element == null ? '' : '「${elementInfo(element!)?.name ?? element}」';
    return switch (code) {
      'stage-placement' => '$name必须直接放在舞台里。',
      'collapsible-panel' => '$name只能放在可折叠的面板里。先在面板设置里打开「可折叠」。',
      'row-elements-only' => '行里只能放元素，不能放容器。',
      'collapsible-needs-title' => '可折叠的分组要有标题。',
      'scroll-top-level' => '滚动分组只能直接放在一列里。',
      'titled-depth' => '带标题的分组最多套一层。',
      'tabs-nested' => '标签页里不能再放标签页。',
      'tabs-in-titled' => '带标题的分组里不能放标签页。',
      'tabs-empty' => '标签页至少要有一页。',
      'no-stage' => '布局至少要有一个舞台。',
      'viewer-outside-stage' => '图片区必须留在舞台里。',
      'required-missing' => '$name是必需的，必须留在布局里。',
      'required-locked' => '必需的元素不能拿掉。',
      'group-in-group' => '分组里不能再放分组。',
      _ => '不能放在那里。',
    };
  }
}

/// 按官网的规则检查布局。[checkRequired] 时还检查必需元素都在。
List<LayoutProblem> validateLayout(PageLayout layout, {bool checkRequired = true}) {
  final problems = <LayoutProblem>[];
  final firstColumn = layout.columns.firstOrNull;
  final seen = <String>{};

  void element(String id, bool directlyInStage) {
    final info = elementInfo(id);
    if (info == null) return;
    if (info.singleton && seen.contains(id)) return;
    seen.add(id);
    if (info.placement == 'stageTop' && !directlyInStage) {
      problems.add(LayoutProblem('stage-placement', id));
    }
    if (info.placement == 'collapsiblePanel' &&
        !(firstColumn is LayoutPanel && firstColumn.collapsible)) {
      problems.add(LayoutProblem('collapsible-panel', id));
    }
  }

  void walk(
    List<LayoutNode> items, {
    required bool top,
    required int depth,
    required bool inTabs,
    required bool stage,
  }) {
    for (final n in items) {
      switch (n) {
        case LayoutElement e:
          element(e.id, stage);
        case LayoutRow r:
          for (final x in r.items) {
            if (x is LayoutElement) {
              element(x.id, false);
            } else {
              problems.add(const LayoutProblem('row-elements-only'));
            }
          }
        case LayoutGroup g:
          final titled = g.title != null;
          if (g.collapsible && !titled) {
            problems.add(const LayoutProblem('collapsible-needs-title'));
            break;
          }
          if (g.scroll && !top) {
            problems.add(const LayoutProblem('scroll-top-level'));
            break;
          }
          final d = titled ? depth + 1 : depth;
          if (d > 2) {
            problems.add(const LayoutProblem('titled-depth'));
            break;
          }
          if (g.headerElement != null) element(g.headerElement!, false);
          walk(g.items, top: false, depth: d, inTabs: inTabs, stage: false);
        case LayoutTabs t:
          if (inTabs) {
            problems.add(const LayoutProblem('tabs-nested'));
          } else if (depth > 0) {
            problems.add(const LayoutProblem('tabs-in-titled'));
          } else if (t.tabs.isEmpty) {
            problems.add(const LayoutProblem('tabs-empty'));
          } else {
            for (final tab in t.tabs) {
              walk(tab.items, top: false, depth: depth, inTabs: true, stage: false);
            }
          }
      }
    }
  }

  for (final c in layout.columns) {
    walk(c.items, top: true, depth: 0, inTabs: false, stage: c is LayoutStage);
  }
  if (!layout.columns.any((c) => c is LayoutStage)) problems.add(const LayoutProblem('no-stage'));
  final viewerInStage = layout.columns.whereType<LayoutStage>().any(
    (s) => s.items.any((n) => n is LayoutElement && n.id == 'results-viewer'),
  );
  if (!viewerInStage) problems.add(const LayoutProblem('viewer-outside-stage'));
  if (checkRequired) {
    final placed = layout.placedElements.toSet();
    for (final e in layoutElements) {
      if (e.required && !placed.contains(e.id)) {
        problems.add(LayoutProblem('required-missing', e.id));
      }
    }
  }
  return problems;
}

// ------------------------------------------------------------ 图片区工具条

/// 图片区上下左右四条工具条上能放的东西（官网的 viewer widgets）。
class ViewerWidgetInfo {
  const ViewerWidgetInfo(
    this.id,
    this.name,
    this.description,
    this.category, {
    this.needsImage = true,
    this.hideBelow,
  });

  final String id;
  final String name;
  final String description;

  /// actions / display / save / layout
  final String category;

  /// 只在选中了图时显示。
  final bool needsImage;

  /// 图片区比这个窄时藏起来（像素）。
  final int? hideBelow;
}

const viewerWidgets = <ViewerWidgetInfo>[
  ViewerWidgetInfo('divider', '分隔线', '一条分隔线，可以放好几个。', 'layout', needsImage: false),
  ViewerWidgetInfo('actions.enhance', '增强', '增强选中的图。', 'actions'),
  ViewerWidgetInfo('actions.variations', '变体', '生成选中的图的变体。', 'actions'),
  ViewerWidgetInfo('actions.upscale', '放大', '放大选中的图。', 'actions'),
  ViewerWidgetInfo('actions.set-init', '用作基础图', '把选中的图用作图生图的基础图。', 'actions'),
  ViewerWidgetInfo('actions.edit', '编辑图片', '在画布里编辑选中的图。', 'actions'),
  ViewerWidgetInfo('actions.inpaint', '局部重绘', '打开选中的图做局部重绘。', 'actions'),
  ViewerWidgetInfo('actions.send-to-tools', '导演工具', '在导演工具里打开选中的图。', 'actions'),
  ViewerWidgetInfo('display.resolution', '尺寸', '显示当前这张图的尺寸。', 'display', hideBelow: 500),
  ViewerWidgetInfo('display.settings', '显示设置', '小图放大显示、透明背景这些显示选项。', 'display'),
  ViewerWidgetInfo('display.old-compare', '看旧图', '在处理后的图和原图之间切换。只在处理过的图上显示。', 'display'),
  ViewerWidgetInfo('save.pin', '钉图', '把选中的图钉到钉图板上；旁边是「对比」，和钉的图分两格看。', 'save'),
  ViewerWidgetInfo('save.copy', '复制图片', '把选中的图复制到剪贴板。', 'save'),
  ViewerWidgetInfo('save.download', '另存为', '另存选中的图；旁边是「在文件夹中显示」和「收藏」。', 'save'),
  ViewerWidgetInfo('save.seed', '复用种子', '显示种子，点一下填进种子框。', 'save', hideBelow: 700),
];

ViewerWidgetInfo? viewerWidgetInfo(String id) => viewerWidgets.where((w) => w.id == id).firstOrNull;

const viewerSides = ['top', 'bottom', 'left', 'right'];
const viewerZones = ['start', 'center', 'end'];

/// 一条工具条：开头、中间、结尾三段，每段是几组（一组共用一个按钮框）。
class ViewerBar {
  ViewerBar({Map<String, List<List<String>>>? zones, this.overflow, this.hideWithoutImage = false})
    : zones = zones ?? {};

  factory ViewerBar.fromJson(Map<String, Object?> m) => ViewerBar(
    zones: {
      for (final z in viewerZones)
        if (m[z] is List)
          z: [
            for (final g in m[z] as List)
              [
                for (final w in (g is List ? g : [g]))
                  if (viewerWidgetInfo('$w') != null) '$w',
              ],
          ].where((g) => g.isNotEmpty).toList(),
    },
    overflow: _str(m['overflow']),
    hideWithoutImage: m['hideWithout'] == 'image',
  );

  Map<String, List<List<String>>> zones;

  /// menu（放不下的收进菜单）或 wrap（换行）。
  String? overflow;
  bool hideWithoutImage;

  bool get isEmpty => zones.values.every((z) => z.isEmpty);

  Map<String, Object?> toJson() => {
    for (final e in zones.entries)
      if (e.value.isNotEmpty) e.key: e.value,
    'overflow': ?overflow,
    if (hideWithoutImage) 'hideWithout': 'image',
  };
}

class ViewerBars {
  ViewerBars(this.sides);

  factory ViewerBars.fromJson(Object? json) {
    if (json is! Map) return ViewerBars.defaults();
    return ViewerBars({
      for (final s in viewerSides)
        if (json[s] is Map) s: ViewerBar.fromJson((json[s] as Map).cast()),
    });
  }

  /// 官网默认：上面一条动作，下面左边尺寸、显示设置、种子，右边钉图、复制、下载。
  factory ViewerBars.defaults() => ViewerBars.fromJson(const {
    'top': {
      'center': [
        [
          'actions.enhance',
          'actions.variations',
          'actions.upscale',
          'divider',
          'actions.set-init',
          'actions.edit',
          'actions.inpaint',
          'actions.send-to-tools',
        ],
      ],
    },
    'bottom': {
      'overflow': 'wrap',
      'start': [
        ['display.resolution', 'divider', 'display.settings', 'save.seed'],
      ],
      'end': [
        ['display.old-compare'],
        ['save.pin', 'save.copy', 'save.download'],
      ],
    },
  });

  final Map<String, ViewerBar> sides;

  ViewerBar? operator [](String side) => sides[side];

  Map<String, Object?> toJson() => {
    for (final e in sides.entries)
      if (!e.value.isEmpty) e.key: e.value.toJson(),
  };

  Set<String> get placed => {
    for (final b in sides.values)
      for (final z in b.zones.values)
        for (final g in z)
          for (final w in g)
            if (w != 'divider') w,
  };
}

/// 舞台里图片区的工具条设置（放在 results-viewer 元素的 options.bars 里）。
ViewerBars barsOf(PageLayout layout) {
  for (final s in layout.columns.whereType<LayoutStage>()) {
    for (final n in s.items) {
      if (n is LayoutElement && n.id == 'results-viewer') {
        return n.options.containsKey('bars')
            ? ViewerBars.fromJson(n.options['bars'])
            : ViewerBars.defaults();
      }
    }
  }
  return ViewerBars.defaults();
}

void setBars(PageLayout layout, ViewerBars bars) {
  for (final s in layout.columns.whereType<LayoutStage>()) {
    for (final n in s.items) {
      if (n is LayoutElement && n.id == 'results-viewer') n.options['bars'] = bars.toJson();
    }
  }
}

// ------------------------------------------------------------ 内置布局

/// 官网的五套布局（2026-12-08 从官网前端取的，原样保留，只在显示时翻译文字）。
final List<PageLayout> builtInLayouts = [
  for (final j in jsonDecode(_builtInJson) as List) PageLayout.fromJson((j as Map).cast()),
];

const defaultLayoutId = 'layout-a';

PageLayout builtInLayout(String id) =>
    (builtInLayouts.where((l) => l.id == id).firstOrNull ?? builtInLayouts.first).copy();

/// 布局名：官网叫 Layout A–E。
String layoutName(PageLayout l) => switch (l.id) {
  'layout-a' => '布局 A',
  'layout-b' => '布局 B',
  'layout-c' => '布局 C',
  'layout-d' => '布局 D',
  'layout-e' => '布局 E',
  _ => l.name,
};

const _builtInJson = r'''
[{"schemaVersion":1,"id":"layout-a","name":"Layout A","builtIn":true,"columns":[{"kind":"panel","id":"sidebar","name":"image.settings","width":400,"minWidth":400,"maxWidth":700,"shrinkPriority":2,"items":[{"kind":"row","className":"image-gen-nav-row","bar":true,"justify":"start","gap":6,"items":[{"kind":"element","id":"nav-back","flex":0},{"kind":"element","id":"anlas-balance","flex":0},{"kind":"element","id":"spacer","flex":1},{"kind":"element","id":"reset-inputs","flex":0},{"kind":"element","id":"nav-menu","flex":0}]},{"kind":"group","scroll":true,"items":[{"kind":"group","inset":true,"gap":16,"items":[{"kind":"element","id":"dev-tools"},{"kind":"element","id":"model-mode-row"},{"kind":"element","id":"legacy-notice"},{"kind":"element","id":"prompt"},{"kind":"element","id":"characters"},{"kind":"group","title":"image.imageInputs","gap":10,"items":[{"kind":"element","id":"input-image"},{"kind":"element","id":"vibe-transfer"},{"kind":"element","id":"character-references"}]},{"kind":"group","title":"image.imageSettings","items":[{"kind":"element","id":"resolution"},{"kind":"element","id":"image-count"}]}]}]},{"kind":"group","className":"image-gen-footer","inset":true,"gap":10,"items":[{"kind":"group","title":"image.aiSettings","collapsible":true,"collapsed":true,"summaryRows":[["steps","guidance","seed","sampler"],["cfg-rescale","noise-schedule","legacy-uc"]],"headerElement":"ai-settings-reset","items":[{"kind":"element","id":"steps"},{"kind":"element","id":"guidance"},{"kind":"row","gap":10,"items":[{"kind":"element","id":"seed","flex":0},{"kind":"element","id":"sampler"}]},{"kind":"group","title":"image.advancedSettings","collapsible":true,"collapsed":true,"items":[{"kind":"element","id":"cfg-rescale"},{"kind":"element","id":"noise-schedule"},{"kind":"element","id":"legacy-uc"}]}]},{"kind":"element","id":"banner-stack"},{"kind":"element","id":"generate"}]}]},{"kind":"stage","items":[{"kind":"element","id":"results-viewer"}]},{"kind":"panel","id":"history-rail","name":"image.history","icon":"history","width":140,"minWidth":140,"maxWidth":420,"collapsible":true,"shrinkPriority":1,"items":[{"kind":"element","id":"history"}],"collapseStyle":"icon"}]},{"schemaVersion":1,"id":"layout-b","name":"Layout B","builtIn":true,"columns":[{"kind":"panel","id":"params","collapsible":true,"name":"Nav + Settings","width":340,"minWidth":350,"maxWidth":500,"shrinkPriority":3,"items":[{"kind":"row","className":"image-gen-nav-row","bar":true,"justify":"start","gap":6,"items":[{"kind":"element","id":"nav-back","flex":0},{"kind":"element","id":"anlas-balance","flex":0},{"kind":"element","id":"spacer","flex":1},{"kind":"element","id":"reset-inputs","flex":0},{"kind":"element","id":"nav-menu","flex":0},{"kind":"element","id":"panel-collapse","flex":0}]},{"kind":"group","scroll":true,"items":[{"kind":"group","inset":true,"items":[{"kind":"element","id":"model-mode-row"}]},{"kind":"element","id":"divider"},{"kind":"group","inset":true,"gap":20,"items":[{"kind":"element","id":"legacy-notice"},{"kind":"element","id":"dev-tools"}]},{"kind":"group","title":"image.imageSettings","inset":true,"items":[{"kind":"element","id":"resolution"},{"kind":"element","id":"image-count"}]},{"kind":"group","inset":true,"items":[{"kind":"group","title":"image.aiSettings","collapsible":true,"summaryRows":[["steps","guidance","seed","sampler"],["cfg-rescale","noise-schedule","legacy-uc"]],"headerElement":"ai-settings-reset","items":[{"kind":"element","id":"steps"},{"kind":"element","id":"guidance"},{"kind":"row","gap":20,"items":[{"kind":"element","id":"seed","flex":0},{"kind":"element","id":"sampler"}]},{"kind":"group","title":"image.advancedSettings","collapsible":true,"collapsed":true,"items":[{"kind":"element","id":"cfg-rescale"},{"kind":"element","id":"noise-schedule"},{"kind":"element","id":"legacy-uc"}]}]}]}]},{"kind":"group","className":"image-gen-footer","inset":true,"gap":15,"items":[{"kind":"element","id":"banner-stack"},{"kind":"element","id":"generate"}]}]},{"kind":"stage","items":[{"kind":"element","id":"results-viewer","options":{"bars":{"right":{"center":[["actions.enhance","actions.variations","actions.upscale","actions.set-init","actions.edit","actions.inpaint","actions.send-to-tools"]]},"bottom":{"overflow":"wrap","start":[["display.resolution","display.settings"]],"end":[["display.old-compare"],["save.contest","save.pin","save.copy","save.download"],["save.info"],["save.explore-upload"]]}}}},{"kind":"group","background":"bg2","gap":0,"inset":true,"dragTop":true,"minHeight":250,"items":[{"kind":"element","id":"prompt","options":{"fill":true,"disableUcDetach":true}}]}]},{"kind":"panel","id":"inputs","name":"History + Inputs","width":320,"minWidth":280,"maxWidth":500,"collapsible":true,"collapseStyle":"rail","shrinkPriority":2,"items":[{"kind":"group","height":300,"minHeight":250,"maxHeight":400,"dragBottom":true,"items":[{"kind":"element","id":"history"}]},{"kind":"group","scroll":true,"items":[{"kind":"group","inset":true,"gap":10,"items":[{"kind":"element","id":"import-image"},{"kind":"tabs","id":"input-tabs","tabs":[{"title":"Image","icon":"img2img","items":[{"kind":"group","items":[{"kind":"element","id":"input-image"}]}]},{"title":"Characters","icon":"person","items":[{"kind":"group","items":[{"kind":"element","id":"characters"}]}]},{"title":"Vibes","icon":"vibe-transfer","items":[{"kind":"group","items":[{"kind":"element","id":"vibe-transfer"}]}]},{"title":"References","icon":"reference","items":[{"kind":"group","items":[{"kind":"element","id":"character-references"}]}]}]}]}]}]}]},{"schemaVersion":1,"id":"layout-c","name":"Layout C","builtIn":true,"columns":[{"kind":"panel","id":"controls","name":"image.settings","width":380,"minWidth":340,"maxWidth":560,"shrinkPriority":2,"items":[{"kind":"row","className":"image-gen-nav-row","bar":true,"justify":"start","gap":6,"items":[{"kind":"element","id":"nav-back","flex":0},{"kind":"element","id":"reset-inputs","flex":0},{"kind":"element","id":"nav-menu","flex":0},{"kind":"element","id":"spacer","flex":1},{"kind":"element","id":"anlas-balance","flex":0}]},{"kind":"group","className":"image-gen-footer","inset":true,"gap":15,"items":[{"kind":"element","id":"banner-stack"},{"kind":"element","id":"generate"}]},{"kind":"group","scroll":true,"items":[{"kind":"group","inset":true,"gap":10,"items":[{"kind":"tabs","id":"focus-tabs","tabs":[{"title":"Prompt","icon":"prompt","items":[{"kind":"group","gap":10,"items":[{"kind":"element","id":"legacy-notice"},{"kind":"element","id":"dev-tools"},{"kind":"element","id":"prompt","options":{"minLines":10,"maxLines":18}},{"kind":"element","id":"characters"}]}]},{"title":"Image","icon":"img2img","items":[{"kind":"group","gap":10,"items":[{"kind":"element","id":"input-image"},{"kind":"element","id":"vibe-transfer"},{"kind":"element","id":"character-references"}]}]},{"title":"Settings","icon":"settings","items":[{"kind":"group","gap":10,"items":[{"kind":"element","id":"model-mode-row"},{"kind":"element","id":"resolution"},{"kind":"element","id":"image-count"},{"kind":"element","id":"steps"},{"kind":"element","id":"guidance"},{"kind":"row","gap":20,"items":[{"kind":"element","id":"seed","flex":0},{"kind":"element","id":"sampler"}]},{"kind":"group","title":"image.advancedSettings","collapsible":true,"collapsed":true,"inline":true,"items":[{"kind":"element","id":"cfg-rescale"},{"kind":"element","id":"noise-schedule"},{"kind":"element","id":"legacy-uc"}]}]}]}]}]}]}]},{"kind":"stage","items":[{"kind":"element","id":"results-viewer"}]},{"kind":"panel","id":"history-rail","name":"image.history","icon":"history","width":140,"minWidth":140,"maxWidth":420,"collapsible":true,"collapseStyle":"rail","shrinkPriority":1,"items":[{"kind":"element","id":"history"}]}]},{"schemaVersion":1,"id":"layout-d","name":"Layout D","builtIn":true,"columns":[{"kind":"panel","id":"creative","name":"Prompt","width":400,"minWidth":360,"maxWidth":640,"shrinkPriority":3,"items":[{"kind":"row","className":"image-gen-nav-row","bar":true,"justify":"start","gap":6,"items":[{"kind":"element","id":"nav-back","flex":0},{"kind":"element","id":"anlas-balance","flex":0},{"kind":"element","id":"spacer","flex":1},{"kind":"element","id":"reset-inputs","flex":0},{"kind":"element","id":"nav-menu","flex":0}]},{"kind":"group","scroll":true,"items":[{"kind":"group","inset":true,"items":[{"kind":"element","id":"model-mode-row"}]},{"kind":"element","id":"divider"},{"kind":"group","inset":true,"gap":10,"items":[{"kind":"element","id":"legacy-notice"},{"kind":"element","id":"dev-tools"},{"kind":"tabs","id":"prompt-tabs","tabs":[{"title":"Prompt","icon":"prompt","items":[{"kind":"element","id":"prompt","options":{"minLines":8,"maxLines":14}}]},{"title":"Characters","icon":"person","items":[{"kind":"element","id":"characters"}]}]}]},{"kind":"element","id":"divider"},{"kind":"group","inset":true,"gap":10,"items":[{"kind":"element","id":"import-image"},{"kind":"tabs","id":"input-tabs","tabs":[{"title":"Image","icon":"img2img","items":[{"kind":"element","id":"input-image"}]},{"title":"Vibes","icon":"vibe-transfer","items":[{"kind":"element","id":"vibe-transfer"}]},{"title":"References","icon":"reference","items":[{"kind":"element","id":"character-references"}]}]}]}]},{"kind":"group","className":"image-gen-footer","inset":true,"gap":15,"items":[{"kind":"element","id":"banner-stack"},{"kind":"element","id":"generate"}]}]},{"kind":"stage","items":[{"kind":"element","id":"results-viewer","options":{"bars":{"top":{"overflow":"wrap","start":[["display.resolution","divider","display.settings"]],"end":[["display.old-compare"],["save.contest","save.pin","save.copy","save.download"],["save.info"],["save.explore-upload"]]},"bottom":{"center":[["actions.enhance","actions.variations","actions.upscale","divider","actions.set-init","actions.edit","actions.inpaint","actions.send-to-tools"]]}}}}]},{"kind":"panel","id":"settings","name":"image.settings","width":320,"minWidth":280,"maxWidth":460,"collapsible":true,"collapseStyle":"rail","shrinkPriority":2,"items":[{"kind":"group","scroll":true,"items":[{"kind":"group","inset":true,"gap":10,"items":[{"kind":"element","id":"resolution"},{"kind":"element","id":"image-count"},{"kind":"element","id":"steps"},{"kind":"element","id":"guidance"},{"kind":"row","gap":20,"items":[{"kind":"element","id":"seed","flex":0},{"kind":"element","id":"sampler"}]},{"kind":"group","title":"image.advancedSettings","collapsible":true,"collapsed":true,"inline":true,"items":[{"kind":"element","id":"cfg-rescale"},{"kind":"element","id":"noise-schedule"},{"kind":"element","id":"legacy-uc"}]}]}]}]},{"kind":"panel","id":"history-rail","name":"image.history","icon":"history","width":140,"minWidth":140,"maxWidth":420,"collapsible":true,"collapseStyle":"rail","shrinkPriority":1,"items":[{"kind":"element","id":"history"}]}]},{"schemaVersion":1,"id":"layout-e","name":"Layout E","builtIn":true,"columns":[{"kind":"panel","id":"history-rail","name":"image.history","icon":"history","width":320,"minWidth":200,"maxWidth":800,"collapsible":true,"collapseStyle":"rail","shrinkPriority":2,"items":[{"kind":"element","id":"history"}]},{"kind":"stage","items":[{"kind":"element","id":"results-viewer","options":{"bars":{"top":{"start":[["display.resolution"]]},"right":{"start":[["display.settings"],["display.old-compare"],["save.contest","save.pin","save.copy","save.download"],["save.info"],["save.explore-upload"]]},"bottom":{"center":[["actions.enhance","actions.variations","actions.upscale","divider","actions.set-init","actions.edit","actions.inpaint","actions.send-to-tools"]]}}}}]},{"kind":"panel","id":"settings","name":"image.settings","width":320,"minWidth":280,"maxWidth":460,"collapsible":true,"collapseStyle":"rail","shrinkPriority":1,"items":[{"kind":"group","scroll":true,"items":[{"kind":"group","inset":true,"gap":10,"items":[{"kind":"element","id":"resolution"},{"kind":"element","id":"image-count"},{"kind":"element","id":"steps"},{"kind":"element","id":"guidance"},{"kind":"row","gap":20,"items":[{"kind":"element","id":"seed","flex":0},{"kind":"element","id":"sampler"}]},{"kind":"group","title":"image.advancedSettings","collapsible":true,"collapsed":true,"inline":true,"items":[{"kind":"element","id":"cfg-rescale"},{"kind":"element","id":"noise-schedule"},{"kind":"element","id":"legacy-uc"}]}]}]}]},{"kind":"panel","id":"controls","name":"image.settings","width":450,"minWidth":450,"maxWidth":640,"shrinkPriority":3,"items":[{"kind":"row","className":"image-gen-nav-row","bar":true,"justify":"start","gap":6,"items":[{"kind":"element","id":"reset-inputs","flex":0},{"kind":"element","id":"nav-menu","flex":0},{"kind":"element","id":"spacer","flex":1},{"kind":"element","id":"anlas-balance","flex":0},{"kind":"element","id":"nav-back","flex":0}]},{"kind":"group","scroll":true,"items":[{"kind":"group","inset":true,"items":[{"kind":"element","id":"model-mode-row"}]},{"kind":"element","id":"divider"},{"kind":"group","inset":true,"items":[{"kind":"element","id":"import-image"}]},{"kind":"element","id":"divider"},{"kind":"group","inset":true,"gap":20,"items":[{"kind":"element","id":"legacy-notice"},{"kind":"element","id":"dev-tools"},{"kind":"element","id":"prompt","options":{"minLines":6,"maxLines":10}}]},{"kind":"element","id":"divider"},{"kind":"group","inset":true,"gap":10,"items":[{"kind":"tabs","id":"input-tabs","tabs":[{"title":"Image","icon":"img2img","items":[{"kind":"element","id":"input-image"}]},{"title":"Vibes","icon":"vibe-transfer","items":[{"kind":"element","id":"vibe-transfer"}]},{"title":"References","icon":"reference","items":[{"kind":"element","id":"character-references"}]}]}]},{"kind":"element","id":"divider"},{"kind":"group","inset":true,"items":[{"kind":"element","id":"characters"}]}]},{"kind":"group","className":"image-gen-footer","inset":true,"gap":15,"items":[{"kind":"element","id":"banner-stack"},{"kind":"element","id":"generate"}]}]}]}]
''';
