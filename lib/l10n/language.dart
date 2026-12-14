import 'package:flutter/widgets.dart';

import 'generated/app_localizations.dart';

/// 设置里用 BCP 47 标签，菜单始终显示各语言的原名，切错后也容易找回来。
enum AppLanguage {
  system('system', null, null),
  simplified('zh-Hans', Locale('zh'), '简体中文'),
  traditional('zh-Hant', Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'), '繁體中文'),
  english('en', Locale('en'), 'English'),
  japanese('ja', Locale('ja'), '日本語');

  const AppLanguage(this.tag, this.locale, this.nativeName);

  final String tag;
  final Locale? locale;
  final String? nativeName;

  static AppLanguage fromTag(Object? value) =>
      values.where((lang) => lang.tag == value).firstOrNull ?? system;

  /// 尊重系统的语言优先级。中文优先看文字种类，系统没提供时再看地区。
  AppLanguage resolve(List<Locale> preferences) {
    if (this != system) return this;
    for (final preference in preferences) {
      switch (preference.languageCode) {
        case 'zh':
          return switch (preference.scriptCode) {
            'Hant' => traditional,
            'Hans' => simplified,
            _ =>
              const {'TW', 'HK', 'MO'}.contains(preference.countryCode) ? traditional : simplified,
          };
        case 'ja':
          return japanese;
        case 'en':
          return english;
      }
    }
    return english;
  }
}

/// 没有 BuildContext 的请求校验、控制器和枚举按当前应用语言生成提示。
/// 在主界面启动前（含单元测试）沿用原来的简体中文。
AppLocalizations _current = lookupAppLocalizations(const Locale('zh'));
AppLocalizations get tr => _current;

void setAppLocale(Locale locale) {
  _current = lookupAppLocalizations(locale);
}

extension LocalizedContext on BuildContext {
  /// 订阅 Flutter 的语言变化。单独嵌入、未注册应用 delegate 的控件用默认文案。
  AppLocalizations get l10n => AppLocalizations.of(this) ?? tr;
}
