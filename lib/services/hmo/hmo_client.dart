import '../../models/hmo_models.dart';

/// Credentials for one HMO portal.
class HmoCredentials {
  final String user;
  final String password;
  const HmoCredentials(this.user, this.password);

  bool get isComplete => user.isNotEmpty && password.isNotEmpty;
}

/// What one portal search returns.
class HmoSearchResult {
  final List<HmoMember> records;

  /// Total matches on the portal, when larger than [records].
  final int? total;

  /// A short line shown above the results (e.g. what the list means).
  final String? notice;

  const HmoSearchResult(this.records, {this.total, this.notice});
}

/// One client per HMO. [login] returns an opaque logged-in session; [search]
/// runs the lookup with it and throws [HmoSessionExpired] when the portal has
/// logged us out, so the registry can log in again and retry once.
abstract class HmoClient {
  String get id;
  String get label;

  /// What the query box accepts, used in "not found" messages.
  String get queryHint;

  Future<Object> login(HmoCredentials creds);
  Future<HmoSearchResult> search(Object session, String query);
}

/// Wrong username/password, or the portal refused the login.
class HmoLoginFailed implements Exception {
  final String hmo;
  final String? detail;
  const HmoLoginFailed(this.hmo, [this.detail]);
  @override
  String toString() => '$hmo login failed${detail == null ? '' : ': $detail'}';
}

/// The portal answered like a logged-out user.
class HmoSessionExpired implements Exception {
  final String hmo;
  const HmoSessionExpired(this.hmo);
  @override
  String toString() => '$hmo session expired';
}

/// The portal is down or answered with something we cannot read.
class HmoPortalError implements Exception {
  final String message;
  const HmoPortalError(this.message);
  @override
  String toString() => message;
}

int _memberRichness(HmoMember m) {
  var score = 0;
  if (m.status == 'eligible') {
    score += 100;
  } else if (m.status == 'on list') {
    score += 50;
  }
  if (m.hasPhoto) score += 16;
  if (m.dateOfBirth != null && m.dateOfBirth!.isNotEmpty) score += 8;
  if (m.plan != null && m.plan!.isNotEmpty) score += 4;
  if (m.relationship != null && m.relationship!.isNotEmpty) score += 2;
  if (m.sex != null && m.sex!.isNotEmpty) score += 1;
  return score;
}

/// Deduplicates [items] by normalized memberId (or memberId + name when
/// [byNameToo] is true, for portals like PHML where dependants can share the
/// principal's NHIS number), keeping the richest/active row in first-seen order.
List<HmoMember> deduplicateHmoMembers(
  List<HmoMember> items, {
  bool byNameToo = false,
}) {
  final order = <String>[];
  final byKey = <String, HmoMember>{};
  for (final item in items) {
    final normId = item.memberId.replaceAll(RegExp(r'\s+'), '').toUpperCase();
    final normName = item.name
        .trim()
        .replaceAll(RegExp(r'\s+'), ' ')
        .toUpperCase();
    final key = byNameToo
        ? '$normId|$normName'
        : (normId.isNotEmpty ? normId : normName);
    final existing = byKey[key];
    if (existing == null) {
      order.add(key);
      byKey[key] = item;
    } else if (_memberRichness(item) > _memberRichness(existing)) {
      byKey[key] = item;
    }
  }
  return [for (final k in order) byKey[k]!];
}

/// Stable ordering for multi-word name searches: active/eligible members
/// first, and within each group the people whose own name matched the search.
List<HmoMember> activeHmoMembersFirst(
  List<HmoMember> items, [
  List<String> words = const [],
]) {
  final upper = [
    for (final w in words)
      if (w.isNotEmpty) w.toUpperCase(),
  ];
  int rank(HmoMember m) {
    final inactive = m.status == 'not eligible' ? 2 : 0;
    final match = upper.every(m.name.toUpperCase().contains) ? 0 : 1;
    return inactive + match;
  }

  final indexed = items.indexed.toList();
  indexed.sort((a, b) {
    final c = rank(a.$2).compareTo(rank(b.$2));
    return c != 0 ? c : a.$1.compareTo(b.$1);
  });
  return [for (final e in indexed) e.$2];
}

bool needsMoreHmoMatches(Iterable<bool> activeFlags) {
  var count = 0;
  var active = false;
  for (final f in activeFlags) {
    count++;
    if (f) active = true;
  }
  return count < 5 || !active;
}

List<String> hmoLongestWords(Iterable<String> words, [int limit = 3]) {
  final unique = <String>[];
  for (final w in words) {
    if (w.replaceAll(RegExp(r'[^A-Za-z]'), '').length >= 3 &&
        !unique.any((u) => u.toUpperCase() == w.toUpperCase())) {
      unique.add(w);
    }
  }
  final indexed = unique.indexed.toList()
    ..sort((a, b) {
      final c = b.$2.length.compareTo(a.$2.length);
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
  return [for (final e in indexed.take(limit)) e.$2];
}
