import 'package:material_ui/material_ui.dart';

import '../../api/nai_client.dart';
import '../../app/palette.dart';
import '../../core/settings.dart';
import '../../l10n/language.dart';

enum ImageService {
  xinghui(NaiClient.xinghuiUrl),
  official(NaiClient.officialUrl),
  thirdParty(null);

  const ImageService(this.fixedUrl);

  final String? fixedUrl;

  String get label => switch (this) {
    xinghui => tr.xinghuiService,
    official => tr.officialService,
    thirdParty => tr.thirdPartyService,
  };

  String? get keyHint => switch (this) {
    xinghui => tr.xinghuiKeyHint,
    official => tr.officialKeyHint,
    thirdParty => null,
  };

  static ImageService fromUrl(String url) {
    if (url.trim().isEmpty) return xinghui;
    return _byHost(_address(url)?.host);
  }

  static ImageService _byHost(String? host) {
    for (final service in values) {
      if (service.fixedUrl case final address?) {
        if (Uri.parse(address).host == host) return service;
      }
    }
    return thirdParty;
  }

  static String connectionLabel(String url) {
    final host = _address(url)?.host;
    final service = _byHost(host);
    return service == thirdParty ? host ?? url.trim() : service.label;
  }
}

Uri? _address(String url) {
  try {
    return NaiClient.parseBaseUrl(url);
  } on NaiException {
    return null;
  }
}

/// 每个服务各记一份输入，来回切换不丢。旧地址即使带端口、路径也原样保留。
class ConnectionDraft {
  ConnectionDraft(AppSettings settings) : service = ImageService.fromUrl(settings.baseUrl) {
    if (settings.baseUrl.trim().isEmpty) return;
    saved = service;
    if (custom) {
      server.text = settings.baseUrl;
    } else {
      _urls[service] = settings.baseUrl;
    }
    key.text = settings.apiKey;
  }

  ImageService service;

  /// 设置里现在存着的是哪个服务。
  ImageService? saved;
  final server = TextEditingController();
  final _urls = <ImageService, String>{};
  final _keys = {for (final service in ImageService.values) service: TextEditingController()};

  bool get custom => service == ImageService.thirdParty;
  bool get official => service == ImageService.official;
  String get url => custom ? server.text.trim() : _urls[service] ?? service.fixedUrl!;
  TextEditingController get key => _keys[service]!;

  String? get serverError {
    if (!custom) return null;
    if (url.isEmpty) return tr.missingServer;
    return _address(url) == null ? tr.invalidServer(url) : null;
  }

  bool get complete => serverError == null && key.text.trim().isNotEmpty;

  AppSettings connection(ProxyMode mode, String proxy) =>
      AppSettings(baseUrl: url, apiKey: key.text.trim(), proxyMode: mode, proxyAddress: proxy);

  void dispose() {
    server.dispose();
    for (final controller in _keys.values) {
      controller.dispose();
    }
  }
}

class ServiceSelector extends StatelessWidget {
  const ServiceSelector({super.key, required this.draft, required this.onChanged});

  final ConnectionDraft draft;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    Widget choice(ImageService service) {
      final selected = draft.service == service;
      return Expanded(
        flex: service == ImageService.xinghui ? 2 : 3,
        child: Semantics(
          selected: selected,
          button: true,
          child: Material(
            color: selected ? Palette.hover : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () {
                if (selected) return;
                FocusScope.of(context).unfocus();
                draft.service = service;
                onChanged();
              },
              child: SizedBox(
                height: 44,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      service.label,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: selected ? Palette.accent : Palette.muted,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(color: Palette.inset, borderRadius: BorderRadius.circular(12)),
      child: Row(children: [for (final service in ImageService.values) choice(service)]),
    );
  }
}
