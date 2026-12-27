import 'dart:async';
import 'dart:io';

import '../models/hmo_models.dart';
import 'hmo/hmo_client.dart';
import 'hmo/hmo_registry.dart';

/// Thrown with a message that can be shown to staff as-is.
class HmoLookupException implements Exception {
  final String message;
  const HmoLookupException(this.message);
  @override
  String toString() => message;
}

/// Short-lived cache of recent enrollee results, so re-checking the same
/// patient minutes later is instant instead of another portal round trip.
/// Only non-empty results are kept: "not found" may be a typo, and a
/// corrected search should always reach the portal.
class HmoResultCache {
  final Duration ttl;
  final int maxEntries;

  // Insertion-ordered: the first key is always the oldest entry.
  final Map<String, HmoLookupResult> _entries = {};

  HmoResultCache({
    this.ttl = const Duration(minutes: 10),
    this.maxEntries = 50,
  });

  /// The cached result for [key], marked [HmoLookupResult.fromCache], or
  /// null when missing or older than [ttl].
  HmoLookupResult? get(String key, {DateTime? now}) {
    final hit = _entries[key];
    if (hit == null) return null;
    final checkedAt = hit.checkedAt;
    if (checkedAt == null ||
        (now ?? DateTime.now()).difference(checkedAt) > ttl) {
      _entries.remove(key);
      return null;
    }
    // Move to the end so frequently re-checked patients survive eviction.
    _entries.remove(key);
    _entries[key] = hit;
    return hit.copyWith(fromCache: true);
  }

  void put(String key, HmoLookupResult result) {
    if (result.results.isEmpty) {
      _entries.remove(key);
      return;
    }
    _entries.remove(key);
    _entries[key] = result;
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }

  void clear() => _entries.clear();
}

/// Looks patients up on the HMO provider portals (THT, PHML, Hygeia, Bastion Health)
/// directly from the app. The portal logins are compiled into the build
/// with --dart-define-from-file (see lib/services/hmo/hmo_registry.dart).
class HmoService {
  static final _cache = HmoResultCache();

  /// True when this build has a login for [hmo]. For 'all', true when at
  /// least one HMO is configured.
  static bool isConfigured(String hmo) {
    if (hmo == 'all') return configuredHmos.isNotEmpty;
    return HmoRegistry.credentialsFor(hmo).isComplete;
  }

  /// Ids of the HMOs this build has logins for, in registry order.
  static List<String> get configuredHmos => [
    for (final id in HmoRegistry.clients.keys)
      if (HmoRegistry.credentialsFor(id).isComplete) id,
  ];

  /// Start the portal login(s) in the background, so the first search
  /// only waits for the search itself. Safe to call on screen open and
  /// whenever the selected HMO changes; failures are ignored here and
  /// reported by the search if they persist.
  static void warmUp(String hmo) {
    if (hmo == 'all') {
      for (final id in configuredHmos) {
        HmoRegistry.warmUp(id);
      }
    } else {
      HmoRegistry.warmUp(hmo);
    }
  }

  static String _cacheKey(String hmo, String query) =>
      '$hmo:${query.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ')}';

  /// Look [query] up on [hmo] ('tht', 'phml', 'hygeia', 'bastion', or 'all' to check
  /// every configured HMO in parallel). A result checked in the last
  /// 10 minutes is returned instantly unless [forceRefresh] is set.
  static Future<HmoLookupResult> lookup({
    required String hmo,
    required String query,
    bool forceRefresh = false,
    void Function(HmoLookupResult partial)? onPartial,
  }) async {
    final q = query.trim();
    if (q.length < 2) {
      throw const HmoLookupException('Enter at least 2 characters.');
    }
    final key = _cacheKey(hmo, q);
    if (!forceRefresh) {
      final cached = _cache.get(key);
      if (cached != null) return cached;
    }
    final result = hmo == 'all'
        ? await _lookupAll(q, onPartial)
        : await _lookupOne(hmo, q);
    _cache.put(key, result);
    return result;
  }

  /// Every configured HMO at once. One portal failing never hides the
  /// others: the failure is noted above the results, and the lookup only
  /// errors when every HMO failed.
  static Future<HmoLookupResult> _lookupAll(
    String q,
    void Function(HmoLookupResult partial)? onPartial,
  ) async {
    final ids = configuredHmos;
    if (ids.isEmpty) {
      throw const HmoLookupException(
        'No HMO login is configured in this build of the app. Ask whoever '
        'builds the app to add one.',
      );
    }
    final found = <HmoLookupResult>[];
    final outcomes = await Future.wait([
      for (final id in ids)
        _lookupOne(id, q).then<Object>((r) {
          // Show matches as each portal answers.
          if (r.results.isNotEmpty) {
            found.add(r);
            onPartial?.call(
              HmoLookupResult.mergeAll(
                List.of(found),
                failures: const [],
                emptyMessage: '',
                checkedAt: DateTime.now(),
              ),
            );
          }
          return r;
        }, onError: (Object e) => e),
    ]);
    final parts = <HmoLookupResult>[];
    final failures = <String>[];
    for (var i = 0; i < ids.length; i++) {
      final outcome = outcomes[i];
      if (outcome is HmoLookupResult) {
        parts.add(outcome);
      } else {
        final label = HmoRegistry.clients[ids[i]]!.label;
        failures.add(
          outcome is HmoLookupException
              ? 'Could not check $label: ${outcome.message}'
              : 'Could not check $label.',
        );
      }
    }
    if (parts.isEmpty) {
      throw HmoLookupException(
        'Could not check any HMO. ${failures.join(' ')}',
      );
    }
    return HmoLookupResult.mergeAll(
      parts,
      failures: failures,
      emptyMessage:
          'No enrollee found for "$q" on '
          '${parts.map((p) => p.label).join(', ')}. '
          'Check the member ID or spelling.',
      checkedAt: DateTime.now(),
    );
  }

  static Future<HmoLookupResult> _lookupOne(String hmo, String q) async {
    final client = HmoRegistry.clients[hmo];
    if (client == null) throw HmoLookupException('Unknown HMO "$hmo".');
    if (!isConfigured(hmo)) {
      throw HmoLookupException(
        'The ${client.label} login is not configured in this build of the '
        'app. Ask whoever builds the app to add it.',
      );
    }
    try {
      final r = await HmoRegistry.lookup(hmo, q);
      return HmoLookupResult(
        hmo: hmo,
        label: client.label,
        results: r.records,
        total: r.total ?? r.records.length,
        notice: r.notice,
        message: r.records.isEmpty
            ? 'No ${client.label} enrollee found for "$q". '
                  'Check the ${client.queryHint}.'
            : null,
        checkedAt: DateTime.now(),
      );
    } on HmoLoginFailed {
      throw HmoLookupException(
        'Could not sign in to ${client.label}. The ${client.label} login '
        'saved in the app may have changed.',
      );
    } on HmoPortalError catch (e) {
      throw HmoLookupException('${client.label}: ${e.message}');
    } on HmoSessionExpired {
      throw HmoLookupException(
        '${client.label} keeps signing us out. Try again shortly.',
      );
    } on HttpException catch (e) {
      throw HmoLookupException(_networkMessage(client.label, e.message));
    } on SocketException catch (e) {
      throw HmoLookupException(_networkMessage(client.label, e.message));
    } on TlsException catch (e) {
      throw HmoLookupException(
        _networkMessage(client.label, 'secure connection failed: ${e.message}'),
      );
    } on TimeoutException {
      throw HmoLookupException(
        _networkMessage(client.label, 'the portal did not answer in time'),
      );
    } catch (e) {
      throw HmoLookupException('${client.label} check failed: $e');
    }
  }

  /// Keeps the real reason (timeout, DNS, TLS, dropped connection) so a
  /// failure is not hidden behind a blanket "check the internet".
  static String _networkMessage(String label, String detail) {
    final reason = detail.trim();
    if (reason.isEmpty) {
      return 'Could not reach the $label portal. Check the internet '
          'connection and try again.';
    }
    return 'Could not reach the $label portal ($reason). '
        'Check the internet connection and try again.';
  }
}
