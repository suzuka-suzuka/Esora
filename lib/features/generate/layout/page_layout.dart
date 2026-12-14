// 官网的「页面布局」：生图页由几列（面板 / 舞台）组成，每列里放元素、分组、行、标签页。
// 格式和官网一样（schemaVersion 1），导出的文件可以互相导入。五套内置布局照抄官网，
// 只是顶栏多了我们的重置按钮，重新排过（官网的标志我们放白色的程序图标）。
import 'dart:convert';

import '../../../l10n/language.dart';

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
    name: _str(m['name']) ?? tr.custom,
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
  navigation,
  prompt,
  inputs,
  settings,
  output,
  layout;

  String get label => switch (this) {
    ElementCategory.navigation => tr.navigation,
    ElementCategory.prompt => tr.prompt,
    ElementCategory.inputs => tr.references,
    ElementCategory.settings => tr.settings,
    ElementCategory.output => tr.output,
    ElementCategory.layout => tr.layout,
  };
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

final _layoutElements = <String, List<ElementInfo>>{};
List<ElementInfo> get layoutElements => _layoutElements.putIfAbsent(
  tr.localeName,
  () => <ElementInfo>[
    ElementInfo(
      'nav-back',
      tr.backButton,
      tr.backButtonHint,
      ElementCategory.navigation,
      contentSized: true,
      headerCapable: true,
    ),
    ElementInfo(
      'reset-inputs',
      tr.resetButton,
      tr.resetButtonHint,
      ElementCategory.navigation,
      contentSized: true,
      headerCapable: true,
    ),
    ElementInfo(
      'anlas-balance',
      tr.anlas,
      tr.accountHint,
      ElementCategory.navigation,
      contentSized: true,
    ),
    ElementInfo(
      'nav-menu',
      tr.toolsButton,
      tr.toolsButtonHint,
      ElementCategory.navigation,
      contentSized: true,
      required: true,
      headerCapable: true,
      options: [
        ElementOption('direction', tr.openDirection, {
          'auto': tr.automatic,
          'down': tr.down,
          'up': tr.up,
        }, 'auto'),
        ElementOption('anchor', tr.menuWidth, {
          'auto': tr.automatic,
          'panel': tr.matchPanel,
          'button': tr.floatingCard,
        }, 'auto'),
      ],
    ),
    ElementInfo(
      'model',
      tr.model,
      tr.modelOnlyHint,
      ElementCategory.settings,
      hiddenInPalette: true,
    ),
    ElementInfo('model-mode-row', tr.modelAndMode, tr.modelAndModeHint, ElementCategory.settings),
    ElementInfo(
      'divider',
      tr.divider,
      tr.dividerHint,
      ElementCategory.layout,
      singleton: false,
      contentSized: true,
    ),
    ElementInfo(
      'spacer',
      tr.spacer,
      tr.spacerHint,
      ElementCategory.layout,
      singleton: false,
      contentSized: true,
    ),
    ElementInfo(
      'panel-collapse',
      tr.collapseButton,
      tr.collapseButtonHint,
      ElementCategory.navigation,
      singleton: false,
      contentSized: true,
      headerCapable: true,
      placement: 'collapsiblePanel',
    ),
    ElementInfo('legacy-notice', tr.legacyPromptAlert, tr.legacyPromptHint, ElementCategory.prompt),
    ElementInfo(
      'dev-tools',
      tr.developerTools,
      tr.developerToolsHint,
      ElementCategory.settings,
      hiddenInPalette: true,
    ),
    ElementInfo('prompt', tr.prompt, tr.bothPrompts, ElementCategory.prompt, required: true),
    ElementInfo('import-image', tr.importImage, tr.importCardHint, ElementCategory.inputs),
    ElementInfo('input-image', tr.baseImage, tr.baseImageHint, ElementCategory.inputs),
    ElementInfo('characters', tr.characterPrompts, tr.perCharacterHint, ElementCategory.prompt),
    ElementInfo('vibe-transfer', tr.vibeReferences, tr.vibeReferenceImages, ElementCategory.inputs),
    ElementInfo(
      'character-references',
      tr.preciseReference,
      tr.preciseImages,
      ElementCategory.inputs,
    ),
    ElementInfo('resolution', tr.resolution, tr.dimensionsHint, ElementCategory.settings),
    ElementInfo('image-count', tr.imagesToGenerate, tr.samplesHint, ElementCategory.settings),
    ElementInfo('steps', tr.steps, tr.stepsHint, ElementCategory.settings),
    ElementInfo('guidance', tr.promptGuidance, tr.guidanceHint, ElementCategory.settings),
    ElementInfo('seed', tr.seed, tr.seedHintLayout, ElementCategory.settings),
    ElementInfo('sampler', tr.sampler, tr.samplerHint, ElementCategory.settings),
    ElementInfo('cfg-rescale', tr.guidanceRescale, tr.rescaleHint, ElementCategory.settings),
    ElementInfo('noise-schedule', tr.noiseSchedule, tr.noiseScheduleHint, ElementCategory.settings),
    ElementInfo('legacy-uc', tr.legacyNegative, tr.legacyNegativeHint, ElementCategory.settings),
    ElementInfo(
      'ai-settings-reset',
      tr.resetAi,
      tr.resetAiHint,
      ElementCategory.settings,
      contentSized: true,
      headerCapable: true,
    ),
    ElementInfo('banner-stack', tr.banners, tr.bannersHint, ElementCategory.output),
    ElementInfo(
      'generate',
      tr.generateButton,
      tr.generateButton,
      ElementCategory.output,
      required: true,
    ),
    ElementInfo(
      'results-viewer',
      tr.imageViewer,
      tr.viewerHint,
      ElementCategory.output,
      required: true,
      placement: 'stageTop',
    ),
    ElementInfo(
      'history',
      tr.history,
      tr.historyHint,
      ElementCategory.output,
      options: [
        ElementOption('orientation', tr.orientation, {
          'auto': tr.automatic,
          'vertical': tr.vertical,
          'horizontal': tr.horizontal,
        }, 'auto'),
      ],
    ),
  ],
);

ElementInfo? elementInfo(String id) => layoutElements.where((e) => e.id == id).firstOrNull;

/// 官网内置布局里的文字是翻译键或英文，这里按应用语言显示。用户自己写的原样显示。
String layoutText(String? text) => switch (text) {
  null => '',
  'image.settings' => tr.settings,
  'image.history' => tr.history,
  'image.imageInputs' => tr.references,
  'image.imageSettings' => tr.imageSettings,
  'image.aiSettings' => tr.aiSettings,
  'image.advancedSettings' => tr.advancedSettings,
  'Nav + Settings' => tr.navigationSettings,
  'History + Inputs' => tr.historyInputs,
  'Prompt' => tr.prompt,
  'Image' => tr.image,
  'Characters' => tr.character,
  'Vibes' => 'Vibe',
  'References' => tr.preciseReference,
  'Settings' => tr.settings,
  _ => text,
};

// ------------------------------------------------------------ 校验

/// 官网拖放、保存时的问题（dropProblems），[element] 是相关元素的 id。
class LayoutProblem {
  const LayoutProblem(this.code, [this.element]);

  final String code;
  final String? element;

  String get message {
    final name = element == null ? '' : tr.quotedName(elementInfo(element!)?.name ?? element!);
    return switch (code) {
      'stage-placement' => tr.stagePlacement(name),
      'collapsible-panel' => tr.collapsiblePlacement(name),
      'row-elements-only' => tr.rowOnlyElements,
      'collapsible-needs-title' => tr.collapsibleNeedsTitle,
      'scroll-top-level' => tr.scrollTopLevel,
      'titled-depth' => tr.titledDepth,
      'tabs-nested' => tr.tabsNested,
      'tabs-in-titled' => tr.tabsInTitled,
      'tabs-empty' => tr.tabsEmpty,
      'no-stage' => tr.noStage,
      'viewer-outside-stage' => tr.viewerOutsideStage,
      'required-missing' => tr.requiredMissing(name),
      'required-locked' => tr.requiredLocked,
      'group-in-group' => tr.nestedGroup,
      _ => tr.invalidPlacement,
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

final _viewerWidgets = <String, List<ViewerWidgetInfo>>{};
List<ViewerWidgetInfo> get viewerWidgets => _viewerWidgets.putIfAbsent(
  tr.localeName,
  () => <ViewerWidgetInfo>[
    ViewerWidgetInfo('divider', tr.divider, tr.toolbarDividerHint, 'layout', needsImage: false),
    ViewerWidgetInfo('actions.enhance', tr.enhance, tr.enhanceSelected, 'actions'),
    ViewerWidgetInfo('actions.variations', tr.variations, tr.varySelected, 'actions'),
    ViewerWidgetInfo('actions.upscale', tr.upscale, tr.upscaleSelected, 'actions'),
    ViewerWidgetInfo('actions.set-init', tr.useAsBase, tr.baseSelected, 'actions'),
    ViewerWidgetInfo('actions.edit', tr.editImage, tr.editSelected, 'actions'),
    ViewerWidgetInfo('actions.inpaint', tr.inpaint, tr.inpaintSelected, 'actions'),
    ViewerWidgetInfo('actions.send-to-tools', tr.directorTools, tr.directorSelected, 'actions'),
    ViewerWidgetInfo(
      'display.resolution',
      tr.dimensions,
      tr.showDimensions,
      'display',
      hideBelow: 500,
    ),
    ViewerWidgetInfo('display.settings', tr.displaySettings, tr.displayOptionsHint, 'display'),
    ViewerWidgetInfo('display.old-compare', tr.showOriginal, tr.showOriginalHint, 'display'),
    ViewerWidgetInfo('save.pin', tr.pin, tr.pinSelectedHint, 'save'),
    ViewerWidgetInfo('save.copy', tr.copyImage, tr.copySelected, 'save'),
    ViewerWidgetInfo('save.download', tr.saveAs, tr.saveSelectedHint, 'save'),
    ViewerWidgetInfo('save.seed', tr.reuseSeed, tr.reuseSeedHint, 'save', hideBelow: 700),
  ],
);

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
  'layout-a' => tr.layoutA,
  'layout-b' => tr.layoutB,
  'layout-c' => tr.layoutC,
  'layout-d' => tr.layoutD,
  'layout-e' => tr.layoutE,
  _ => l.name,
};

const _builtInJson = r'''
[{"schemaVersion":1,"id":"layout-a","name":"Layout A","builtIn":true,"columns":[{"kind":"panel","id":"sidebar","name":"image.settings","width":400,"minWidth":400,"maxWidth":700,"shrinkPriority":2,"items":[{"kind":"row","className":"image-gen-nav-row","bar":true,"justify":"start","gap":6,"items":[{"kind":"element","id":"nav-back","flex":0},{"kind":"element","id":"anlas-balance","flex":0},{"kind":"element","id":"spacer","flex":1},{"kind":"element","id":"reset-inputs","flex":0},{"kind":"element","id":"nav-menu","flex":0}]},{"kind":"group","scroll":true,"items":[{"kind":"group","inset":true,"gap":16,"items":[{"kind":"element","id":"dev-tools"},{"kind":"element","id":"model-mode-row"},{"kind":"element","id":"legacy-notice"},{"kind":"element","id":"prompt"},{"kind":"element","id":"characters"},{"kind":"group","title":"image.imageInputs","gap":10,"items":[{"kind":"element","id":"input-image"},{"kind":"element","id":"vibe-transfer"},{"kind":"element","id":"character-references"}]},{"kind":"group","title":"image.imageSettings","items":[{"kind":"element","id":"resolution"},{"kind":"element","id":"image-count"}]}]}]},{"kind":"group","className":"image-gen-footer","inset":true,"gap":10,"items":[{"kind":"group","title":"image.aiSettings","collapsible":true,"collapsed":true,"summaryRows":[["steps","guidance","seed","sampler"],["cfg-rescale","noise-schedule","legacy-uc"]],"headerElement":"ai-settings-reset","items":[{"kind":"element","id":"steps"},{"kind":"element","id":"guidance"},{"kind":"row","gap":10,"items":[{"kind":"element","id":"seed","flex":0},{"kind":"element","id":"sampler"}]},{"kind":"group","title":"image.advancedSettings","collapsible":true,"collapsed":true,"items":[{"kind":"element","id":"cfg-rescale"},{"kind":"element","id":"noise-schedule"},{"kind":"element","id":"legacy-uc"}]}]},{"kind":"element","id":"banner-stack"},{"kind":"element","id":"generate"}]}]},{"kind":"stage","items":[{"kind":"element","id":"results-viewer"}]},{"kind":"panel","id":"history-rail","name":"image.history","icon":"history","width":140,"minWidth":140,"maxWidth":420,"collapsible":true,"shrinkPriority":1,"items":[{"kind":"element","id":"history"}],"collapseStyle":"icon"}]},{"schemaVersion":1,"id":"layout-b","name":"Layout B","builtIn":true,"columns":[{"kind":"panel","id":"params","collapsible":true,"name":"Nav + Settings","width":340,"minWidth":350,"maxWidth":500,"shrinkPriority":3,"items":[{"kind":"row","className":"image-gen-nav-row","bar":true,"justify":"start","gap":6,"items":[{"kind":"element","id":"nav-back","flex":0},{"kind":"element","id":"anlas-balance","flex":0},{"kind":"element","id":"spacer","flex":1},{"kind":"element","id":"reset-inputs","flex":0},{"kind":"element","id":"nav-menu","flex":0},{"kind":"element","id":"panel-collapse","flex":0}]},{"kind":"group","scroll":true,"items":[{"kind":"group","inset":true,"items":[{"kind":"element","id":"model-mode-row"}]},{"kind":"element","id":"divider"},{"kind":"group","inset":true,"gap":20,"items":[{"kind":"element","id":"legacy-notice"},{"kind":"element","id":"dev-tools"}]},{"kind":"group","title":"image.imageSettings","inset":true,"items":[{"kind":"element","id":"resolution"},{"kind":"element","id":"image-count"}]},{"kind":"group","inset":true,"items":[{"kind":"group","title":"image.aiSettings","collapsible":true,"summaryRows":[["steps","guidance","seed","sampler"],["cfg-rescale","noise-schedule","legacy-uc"]],"headerElement":"ai-settings-reset","items":[{"kind":"element","id":"steps"},{"kind":"element","id":"guidance"},{"kind":"row","gap":20,"items":[{"kind":"element","id":"seed","flex":0},{"kind":"element","id":"sampler"}]},{"kind":"group","title":"image.advancedSettings","collapsible":true,"collapsed":true,"items":[{"kind":"element","id":"cfg-rescale"},{"kind":"element","id":"noise-schedule"},{"kind":"element","id":"legacy-uc"}]}]}]}]},{"kind":"group","className":"image-gen-footer","inset":true,"gap":15,"items":[{"kind":"element","id":"banner-stack"},{"kind":"element","id":"generate"}]}]},{"kind":"stage","items":[{"kind":"element","id":"results-viewer","options":{"bars":{"right":{"center":[["actions.enhance","actions.variations","actions.upscale","actions.set-init","actions.edit","actions.inpaint","actions.send-to-tools"]]},"bottom":{"overflow":"wrap","start":[["display.resolution","display.settings"]],"end":[["display.old-compare"],["save.contest","save.pin","save.copy","save.download"],["save.info"],["save.explore-upload"]]}}}},{"kind":"group","background":"bg2","gap":0,"inset":true,"dragTop":true,"minHeight":250,"items":[{"kind":"element","id":"prompt","options":{"fill":true,"disableUcDetach":true}}]}]},{"kind":"panel","id":"inputs","name":"History + Inputs","width":320,"minWidth":280,"maxWidth":500,"collapsible":true,"collapseStyle":"rail","shrinkPriority":2,"items":[{"kind":"group","height":300,"minHeight":250,"maxHeight":400,"dragBottom":true,"items":[{"kind":"element","id":"history"}]},{"kind":"group","scroll":true,"items":[{"kind":"group","inset":true,"gap":10,"items":[{"kind":"element","id":"import-image"},{"kind":"tabs","id":"input-tabs","tabs":[{"title":"Image","icon":"img2img","items":[{"kind":"group","items":[{"kind":"element","id":"input-image"}]}]},{"title":"Characters","icon":"person","items":[{"kind":"group","items":[{"kind":"element","id":"characters"}]}]},{"title":"Vibes","icon":"vibe-transfer","items":[{"kind":"group","items":[{"kind":"element","id":"vibe-transfer"}]}]},{"title":"References","icon":"reference","items":[{"kind":"group","items":[{"kind":"element","id":"character-references"}]}]}]}]}]}]}]},{"schemaVersion":1,"id":"layout-c","name":"Layout C","builtIn":true,"columns":[{"kind":"panel","id":"controls","name":"image.settings","width":380,"minWidth":340,"maxWidth":560,"shrinkPriority":2,"items":[{"kind":"row","className":"image-gen-nav-row","bar":true,"justify":"start","gap":6,"items":[{"kind":"element","id":"nav-back","flex":0},{"kind":"element","id":"reset-inputs","flex":0},{"kind":"element","id":"nav-menu","flex":0},{"kind":"element","id":"spacer","flex":1},{"kind":"element","id":"anlas-balance","flex":0}]},{"kind":"group","className":"image-gen-footer","inset":true,"gap":15,"items":[{"kind":"element","id":"banner-stack"},{"kind":"element","id":"generate"}]},{"kind":"group","scroll":true,"items":[{"kind":"group","inset":true,"gap":10,"items":[{"kind":"tabs","id":"focus-tabs","tabs":[{"title":"Prompt","icon":"prompt","items":[{"kind":"group","gap":10,"items":[{"kind":"element","id":"legacy-notice"},{"kind":"element","id":"dev-tools"},{"kind":"element","id":"prompt","options":{"minLines":10,"maxLines":18}},{"kind":"element","id":"characters"}]}]},{"title":"Image","icon":"img2img","items":[{"kind":"group","gap":10,"items":[{"kind":"element","id":"input-image"},{"kind":"element","id":"vibe-transfer"},{"kind":"element","id":"character-references"}]}]},{"title":"Settings","icon":"settings","items":[{"kind":"group","gap":10,"items":[{"kind":"element","id":"model-mode-row"},{"kind":"element","id":"resolution"},{"kind":"element","id":"image-count"},{"kind":"element","id":"steps"},{"kind":"element","id":"guidance"},{"kind":"row","gap":20,"items":[{"kind":"element","id":"seed","flex":0},{"kind":"element","id":"sampler"}]},{"kind":"group","title":"image.advancedSettings","collapsible":true,"collapsed":true,"inline":true,"items":[{"kind":"element","id":"cfg-rescale"},{"kind":"element","id":"noise-schedule"},{"kind":"element","id":"legacy-uc"}]}]}]}]}]}]}]},{"kind":"stage","items":[{"kind":"element","id":"results-viewer"}]},{"kind":"panel","id":"history-rail","name":"image.history","icon":"history","width":140,"minWidth":140,"maxWidth":420,"collapsible":true,"collapseStyle":"rail","shrinkPriority":1,"items":[{"kind":"element","id":"history"}]}]},{"schemaVersion":1,"id":"layout-d","name":"Layout D","builtIn":true,"columns":[{"kind":"panel","id":"creative","name":"Prompt","width":400,"minWidth":360,"maxWidth":640,"shrinkPriority":3,"items":[{"kind":"row","className":"image-gen-nav-row","bar":true,"justify":"start","gap":6,"items":[{"kind":"element","id":"nav-back","flex":0},{"kind":"element","id":"anlas-balance","flex":0},{"kind":"element","id":"spacer","flex":1},{"kind":"element","id":"reset-inputs","flex":0},{"kind":"element","id":"nav-menu","flex":0}]},{"kind":"group","scroll":true,"items":[{"kind":"group","inset":true,"items":[{"kind":"element","id":"model-mode-row"}]},{"kind":"element","id":"divider"},{"kind":"group","inset":true,"gap":10,"items":[{"kind":"element","id":"legacy-notice"},{"kind":"element","id":"dev-tools"},{"kind":"tabs","id":"prompt-tabs","tabs":[{"title":"Prompt","icon":"prompt","items":[{"kind":"element","id":"prompt","options":{"minLines":8,"maxLines":14}}]},{"title":"Characters","icon":"person","items":[{"kind":"element","id":"characters"}]}]}]},{"kind":"element","id":"divider"},{"kind":"group","inset":true,"gap":10,"items":[{"kind":"element","id":"import-image"},{"kind":"tabs","id":"input-tabs","tabs":[{"title":"Image","icon":"img2img","items":[{"kind":"element","id":"input-image"}]},{"title":"Vibes","icon":"vibe-transfer","items":[{"kind":"element","id":"vibe-transfer"}]},{"title":"References","icon":"reference","items":[{"kind":"element","id":"character-references"}]}]}]}]},{"kind":"group","className":"image-gen-footer","inset":true,"gap":15,"items":[{"kind":"element","id":"banner-stack"},{"kind":"element","id":"generate"}]}]},{"kind":"stage","items":[{"kind":"element","id":"results-viewer","options":{"bars":{"top":{"overflow":"wrap","start":[["display.resolution","divider","display.settings"]],"end":[["display.old-compare"],["save.contest","save.pin","save.copy","save.download"],["save.info"],["save.explore-upload"]]},"bottom":{"center":[["actions.enhance","actions.variations","actions.upscale","divider","actions.set-init","actions.edit","actions.inpaint","actions.send-to-tools"]]}}}}]},{"kind":"panel","id":"settings","name":"image.settings","width":320,"minWidth":280,"maxWidth":460,"collapsible":true,"collapseStyle":"rail","shrinkPriority":2,"items":[{"kind":"group","scroll":true,"items":[{"kind":"group","inset":true,"gap":10,"items":[{"kind":"element","id":"resolution"},{"kind":"element","id":"image-count"},{"kind":"element","id":"steps"},{"kind":"element","id":"guidance"},{"kind":"row","gap":20,"items":[{"kind":"element","id":"seed","flex":0},{"kind":"element","id":"sampler"}]},{"kind":"group","title":"image.advancedSettings","collapsible":true,"collapsed":true,"inline":true,"items":[{"kind":"element","id":"cfg-rescale"},{"kind":"element","id":"noise-schedule"},{"kind":"element","id":"legacy-uc"}]}]}]}]},{"kind":"panel","id":"history-rail","name":"image.history","icon":"history","width":140,"minWidth":140,"maxWidth":420,"collapsible":true,"collapseStyle":"rail","shrinkPriority":1,"items":[{"kind":"element","id":"history"}]}]},{"schemaVersion":1,"id":"layout-e","name":"Layout E","builtIn":true,"columns":[{"kind":"panel","id":"history-rail","name":"image.history","icon":"history","width":320,"minWidth":200,"maxWidth":800,"collapsible":true,"collapseStyle":"rail","shrinkPriority":2,"items":[{"kind":"element","id":"history"}]},{"kind":"stage","items":[{"kind":"element","id":"results-viewer","options":{"bars":{"top":{"start":[["display.resolution"]]},"right":{"start":[["display.settings"],["display.old-compare"],["save.contest","save.pin","save.copy","save.download"],["save.info"],["save.explore-upload"]]},"bottom":{"center":[["actions.enhance","actions.variations","actions.upscale","divider","actions.set-init","actions.edit","actions.inpaint","actions.send-to-tools"]]}}}}]},{"kind":"panel","id":"settings","name":"image.settings","width":320,"minWidth":280,"maxWidth":460,"collapsible":true,"collapseStyle":"rail","shrinkPriority":1,"items":[{"kind":"group","scroll":true,"items":[{"kind":"group","inset":true,"gap":10,"items":[{"kind":"element","id":"resolution"},{"kind":"element","id":"image-count"},{"kind":"element","id":"steps"},{"kind":"element","id":"guidance"},{"kind":"row","gap":20,"items":[{"kind":"element","id":"seed","flex":0},{"kind":"element","id":"sampler"}]},{"kind":"group","title":"image.advancedSettings","collapsible":true,"collapsed":true,"inline":true,"items":[{"kind":"element","id":"cfg-rescale"},{"kind":"element","id":"noise-schedule"},{"kind":"element","id":"legacy-uc"}]}]}]}]},{"kind":"panel","id":"controls","name":"image.settings","width":450,"minWidth":450,"maxWidth":640,"shrinkPriority":3,"items":[{"kind":"row","className":"image-gen-nav-row","bar":true,"justify":"start","gap":6,"items":[{"kind":"element","id":"reset-inputs","flex":0},{"kind":"element","id":"nav-menu","flex":0},{"kind":"element","id":"spacer","flex":1},{"kind":"element","id":"anlas-balance","flex":0},{"kind":"element","id":"nav-back","flex":0}]},{"kind":"group","scroll":true,"items":[{"kind":"group","inset":true,"items":[{"kind":"element","id":"model-mode-row"}]},{"kind":"element","id":"divider"},{"kind":"group","inset":true,"items":[{"kind":"element","id":"import-image"}]},{"kind":"element","id":"divider"},{"kind":"group","inset":true,"gap":20,"items":[{"kind":"element","id":"legacy-notice"},{"kind":"element","id":"dev-tools"},{"kind":"element","id":"prompt","options":{"minLines":6,"maxLines":10}}]},{"kind":"element","id":"divider"},{"kind":"group","inset":true,"gap":10,"items":[{"kind":"tabs","id":"input-tabs","tabs":[{"title":"Image","icon":"img2img","items":[{"kind":"element","id":"input-image"}]},{"title":"Vibes","icon":"vibe-transfer","items":[{"kind":"element","id":"vibe-transfer"}]},{"title":"References","icon":"reference","items":[{"kind":"element","id":"character-references"}]}]}]},{"kind":"element","id":"divider"},{"kind":"group","inset":true,"items":[{"kind":"element","id":"characters"}]}]},{"kind":"group","className":"image-gen-footer","inset":true,"gap":15,"items":[{"kind":"element","id":"banner-stack"},{"kind":"element","id":"generate"}]}]}]}]
''';
