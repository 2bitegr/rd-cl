import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../../models/exantas_companion_model.dart'
    show kDefaultExantasOfficeApiBase;

class CustomerBannerPanel extends StatefulWidget {
  const CustomerBannerPanel({super.key, this.client, this.onActivated});

  final http.Client? client;
  final VoidCallback? onActivated;

  @override
  State<CustomerBannerPanel> createState() => _CustomerBannerPanelState();
}

class _CustomerBannerPanelState extends State<CustomerBannerPanel> {
  late final http.Client _client = widget.client ?? http.Client();
  late final Timer _timer;
  Map<String, dynamic>? _banner;
  String? _lastOpenedId;
  bool _loading = true;
  bool _requestPending = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    _timer = Timer.periodic(
        const Duration(seconds: 15), (_) => unawaited(_refresh()));
  }

  @override
  void dispose() {
    _timer.cancel();
    if (widget.client == null) _client.close();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_requestPending) return;
    _requestPending = true;
    Map<String, dynamic>? result;
    try {
      final response = await _client.get(
        Uri.parse('$kDefaultExantasOfficeApiBase/customer-banner'),
        headers: {'accept': 'application/json', 'cache-control': 'no-cache'},
      ).timeout(const Duration(seconds: 8));
      if (response.statusCode == 200) {
        final json = jsonDecode(utf8.decode(response.bodyBytes));
        final banner = json is Map ? json['banner'] : null;
        if (banner is Map<String, dynamic> &&
            banner['title'] is String &&
            banner['body'] is String &&
            banner['label'] is String &&
            _httpsUrl(banner['url']) != null) {
          result = banner;
        }
      }
    } catch (_) {
      // A failed lookup cannot keep an announcement that may have been withdrawn.
    } finally {
      _requestPending = false;
    }
    if (mounted) {
      setState(() {
        _banner = result;
        _loading = false;
      });
      final id = result?['id'];
      if (id is String && id.isNotEmpty && id != _lastOpenedId) {
        _lastOpenedId = id;
        widget.onActivated?.call();
      }
    }
  }

  static Uri? _httpsUrl(dynamic value) {
    final uri = value is String ? Uri.tryParse(value) : null;
    return uri != null &&
            uri.scheme == 'https' &&
            uri.host.isNotEmpty &&
            !uri.hasPort &&
            uri.userInfo.isEmpty
        ? uri
        : null;
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final banner = _banner;
    if (banner == null) {
      return const Center(child: Text('Δεν υπάρχει ενεργή ανακοίνωση.'));
    }
    final image = _httpsUrl(banner['image']);
    final link = _httpsUrl(banner['url'])!;
    const imageHosts = {
      'exantas.eu',
      'www.exantas.eu',
      'office.exantas.eu',
      'api-office.exantas.eu'
    };
    final theme = Theme.of(context);
    final foreground = theme.colorScheme.onPrimary;
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Material(
        color: theme.colorScheme.primary,
        borderRadius: BorderRadius.circular(8),
        clipBehavior: Clip.antiAlias,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (image != null && imageHosts.contains(image.host))
                Image.network(image.toString(),
                    width: double.infinity,
                    height: 180,
                    fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) => const SizedBox.shrink()),
              Text(banner['title'],
                  style:
                      theme.textTheme.titleLarge?.copyWith(color: foreground)),
              if ((banner['body'] as String).isNotEmpty)
                Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(banner['body'],
                        style: TextStyle(color: foreground))),
              TextButton.icon(
                style: TextButton.styleFrom(foregroundColor: foreground),
                icon: const Icon(Icons.open_in_new),
                label: Text(banner['label']),
                onPressed: () =>
                    launchUrl(link, mode: LaunchMode.externalApplication),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
