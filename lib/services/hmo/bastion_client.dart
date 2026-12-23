import '../../models/hmo_models.dart';
import 'cookie_session.dart';
import 'hmo_client.dart';
import 'hmo_format.dart';

class _BastionSession {
  final CookieSession http;
  _BastionSession(this.http);
}

/// One row of the eligibility results table, plus the member's
/// benefit-summary link (relative to the portal) when the row has one.
class BastionSearchRow {
  final HmoMember member;
  final String? summaryPath;
  const BastionSearchRow(this.member, this.summaryPath);
}

/// What the benefit-summary page adds to a member: plan, policy dates and
/// label -> value details (annual limit, remaining balance, network, ...).
class BastionBenefit {
  final String? plan;
  final String? coverStarts;
  final String? coverEnds;
  final Map<String, String> extra;
  const BastionBenefit({
    this.plan,
    this.coverStarts,
    this.coverEnds,
    this.extra = const {},
  });

  bool get isEmpty =>
      plan == null && coverStarts == null && coverEnds == null && extra.isEmpty;
}

/// Bastion Health, on its provider portal (portal.bastionhmo.com).
///
/// Login: GET /admin/ for the session cookie, then an AJAX POST to
/// /login.php with {user, pass, role: 'Admin', lang: 'en'}. It answers
/// JSON; msg 'not_change' means signed in, msg 'change' means the portal
/// wants a new password first. Anything else is treated defensively: the
/// eligibility page is loaded to confirm the session really works.
///
/// Verification is Care Authorization > Eligibility and Authorization
/// (/admin/authorization/get_member_for_authorization.html), search by
/// Member ID or Member Name; a numeric query searches by member ID,
/// anything else by name.
///
/// Primary search is the portal's own AJAX endpoint, verified in its
/// public JS (admin/js/erx_main.js, get_memberss_dtls): POST
/// search_memberss_dtls.html (relative to the eligibility page) with
/// stext/stype, answering JSON [{success, member_dtls: [{mm_name,
/// mm_member_id, fathers_name, grandfathers_name, family_name, mm_dob,
/// group_name, ms_id}]}]; success 0 means "Member not found or coverage
/// has expired", so a returned member is eligible. If that answer cannot
/// be read, search falls back to posting the eligibility form itself
/// (request type '1' New Authorization, search_text; select names sent
/// under plausible aliases) and parsing its HTML table: S.No | Member
/// Photo | Member Name | Member ID | Date Of Birth | Corporate Name |
/// Payer | Relation | Active (Yes/No) | Benefit Summary link, fetching
/// the benefit summary for the first few matches.
class BastionClient implements HmoClient {
  static const defaultBase = 'https://portal.bastionhmo.com';

  final String base;
  BastionClient({this.base = defaultBase});

  /// Benefit summaries fetched per search (one extra call each).
  static const maxSummaryLookups = 5;

  static const _eligibilityPath =
      '/admin/authorization/get_member_for_authorization.html';

  @override
  String get id => 'bastion';
  @override
  String get label => 'Bastion Health';
  @override
  String get queryHint => 'Member ID or name';

  static const _ajax = {
    'X-Requested-With': 'XMLHttpRequest',
    'Accept': 'application/json, text/html',
  };

  /// True when [query] looks like a Bastion member ID (digits only).
  static bool isMemberIdQuery(String query) =>
      RegExp(r'^\d+$').hasMatch(query.trim());

  /// The eligibility search form. Select field names are sent under their
  /// plausible aliases (see class doc); [search_text] is the known name.
  static Map<String, String> searchForm(String query) {
    final q = query.trim();
    final type = isMemberIdQuery(q) ? 'member_id' : 'member_name';
    return {
      'request_type': '1',
      'requestType': '1',
      'type': '1',
      'search_type': type,
      'searchType': type,
      'search_by': type,
      'search_text': q,
    };
  }

  /// The portal AJAX search payload (see class doc).
  static Map<String, String> ajaxForm(String query) {
    final q = query.trim();
    return {
      'stext': q,
      'stype': isMemberIdQuery(q) ? 'member_id' : 'member_name',
    };
  }

  static const _ajaxSearchPath =
      '/admin/authorization/search_memberss_dtls.html';

  /// Members from the AJAX JSON answer, or null when [body] is not that
  /// answer (caller then falls back to the HTML form). An empty list is a
  /// real "not found / coverage expired" answer.
  static List<HmoMember>? parseAjaxResults(String body) {
    final data = tryJson(body);
    final groups = data is List ? data : (data is Map ? [data] : null);
    if (groups == null) return null;
    final members = <HmoMember>[];
    var sawShape = false;
    for (final g in groups) {
      if (g is! Map) continue;
      if (!g.containsKey('success') && !g.containsKey('member_dtls')) {
        continue;
      }
      sawShape = true;
      if (str(g['success']) == '0') continue;
      final details = g['member_dtls'];
      if (details is! List) continue;
      for (final item in details) {
        if (item is! Map) continue;
        final row = item.map((k, v) => MapEntry(k.toString(), v));
        final memberId = cleanValue(pick(row, ['mm_member_id', 'member_id']));
        if (memberId == null) continue;
        final nameParts = uniqueValues([
          cleanValue(row['mm_name']),
          cleanValue(row['fathers_name']),
          cleanValue(row['grandfathers_name']),
          cleanValue(row['family_name']),
        ]);
        if (nameParts.isEmpty) continue;
        final corporate = cleanValue(row['group_name']);
        members.add(
          HmoMember(
            hmo: 'bastion',
            memberId: memberId.replaceAll(RegExp(r'\s+'), ''),
            name: titleCase(nameParts.join(' ')),
            dateOfBirth: toDdMmYyyy(str(row['mm_dob'])),
            status: 'eligible',
            familyId: memberId.replaceAll(RegExp(r'\s+'), ''),
            employer: corporate == null ? null : titleCase(corporate),
          ),
        );
      }
    }
    return sawShape ? members : null;
  }

  static bool _looksLikeLoginPage(String body) {
    final b = body.toLowerCase();
    return b.contains('sign into your account') ||
        (b.contains('login.php') && b.contains('name="pass"')) ||
        (b.contains("name='pass'") && b.contains('forgot password'));
  }

  @override
  Future<Object> login(HmoCredentials creds) async {
    final http = CookieSession();
    final page = await http.request('GET', '$base/admin/');
    if (page.status >= 400) {
      throw HmoPortalError(
        'Bastion portal error (${page.status}) on the login page',
      );
    }
    final r = await http.request(
      'POST',
      '$base/login.php',
      form: {
        'user': creds.user,
        'pass': creds.password,
        'role': 'Admin',
        'lang': 'en',
      },
      headers: {..._ajax, 'Referer': '$base/admin/'},
    );
    if (r.status >= 400) {
      throw HmoPortalError('Bastion portal error (${r.status}) on login');
    }
    final data = tryJson(r.body);
    final msg = data is Map ? str(data['msg']) : '';
    final providerInfo = data is Map ? str(data['provider_info']) : '';
    if (msg == 'change' || providerInfo == 'change') {
      throw const HmoPortalError(
        'Bastion wants a new password before this login can be used. '
        'Sign in on the Bastion portal, change the password, then rebuild '
        'the app with the new one.',
      );
    }
    // Confirm the session actually works, whatever shape the answer took.
    final check = await http.request('GET', '$base$_eligibilityPath');
    if (check.status >= 400 || _looksLikeLoginPage(check.body)) {
      final detail = cleanValue(msg);
      throw HmoLoginFailed(
        'Bastion Health',
        detail == null || detail == 'not_change'
            ? 'the portal rejected the username or password'
            : detail,
      );
    }
    return _BastionSession(http);
  }

  @override
  Future<HmoSearchResult> search(Object session, String query) async {
    final s = session as _BastionSession;
    // Primary: the portal's AJAX search. Only an unreadable answer (not a
    // real empty result) falls through to the HTML form below.
    try {
      final ajax = await s.http.request(
        'POST',
        '$base$_ajaxSearchPath',
        form: ajaxForm(query),
        headers: {..._ajax, 'Referer': '$base$_eligibilityPath'},
      );
      if (ajax.status == 401 || ajax.status == 403) {
        throw const HmoSessionExpired('Bastion Health');
      }
      if (ajax.status < 400 && !_looksLikeLoginPage(ajax.body)) {
        final members = parseAjaxResults(ajax.body);
        if (members != null) return HmoSearchResult(members);
      } else if (_looksLikeLoginPage(ajax.body)) {
        throw const HmoSessionExpired('Bastion Health');
      }
    } on HmoSessionExpired {
      rethrow;
    } catch (_) {
      // Network/parse trouble on the AJAX route: try the form route.
    }
    final r = await s.http.request(
      'POST',
      '$base$_eligibilityPath',
      form: searchForm(query),
      headers: {..._ajax, 'Referer': '$base$_eligibilityPath'},
    );
    if (r.status == 401 || r.status == 403) {
      throw const HmoSessionExpired('Bastion Health');
    }
    if (r.status >= 400) {
      throw HmoPortalError('Bastion portal error (${r.status})');
    }
    if (_looksLikeLoginPage(r.body)) {
      throw const HmoSessionExpired('Bastion Health');
    }
    final rows = parseSearchResults(r.body);
    if (rows.isEmpty && !looksLikeResultsPage(r.body)) {
      throw const HmoPortalError(
        'Bastion portal sent an answer the app could not read',
      );
    }
    final members = [for (final row in rows) row.member];
    // Benefit details are a bonus; a failed summary never hides a match.
    final lookups = rows
        .take(maxSummaryLookups)
        .where((row) => row.summaryPath != null)
        .toList();
    if (lookups.isNotEmpty) {
      final benefits = await Future.wait([
        for (final row in lookups) _benefit(s, row.summaryPath!),
      ]);
      for (var i = 0; i < lookups.length; i++) {
        final benefit = benefits[i];
        if (benefit == null || benefit.isEmpty) continue;
        final at = rows.indexOf(lookups[i]);
        members[at] = withBenefit(members[at], benefit);
      }
    }
    return HmoSearchResult(members);
  }

  Future<BastionBenefit?> _benefit(_BastionSession s, String path) async {
    try {
      final url = Uri.parse('$base$_eligibilityPath').resolve(path).toString();
      final r = await s.http.request('GET', url);
      if (r.status >= 400 || _looksLikeLoginPage(r.body)) return null;
      return parseBenefitSummary(r.body);
    } catch (_) {
      return null;
    }
  }

  /// True when [html] is the eligibility results page (even with no
  /// matches), as opposed to some other page the portal sent instead.
  static bool looksLikeResultsPage(String html) {
    final b = html.toLowerCase();
    return b.contains('member id') ||
        b.contains('check eligibility') ||
        b.contains('no record') ||
        b.contains('no member') ||
        b.contains('not found');
  }

  static String _cellText(String cellHtml) =>
      cleanText(cellHtml.replaceAll(RegExp(r'<[^>]*>'), ' '));

  static List<String> _cellsOf(String rowHtml, String tag) => [
    for (final m in RegExp(
      '<$tag\\b[^>]*>(.*?)</$tag>',
      caseSensitive: false,
      dotAll: true,
    ).allMatches(rowHtml))
      m[1]!,
  ];

  /// Parses the eligibility results table. Header rows and rows without a
  /// member ID are skipped; short rows are padded so a missing trailing
  /// column never shifts the fields that are there.
  static List<BastionSearchRow> parseSearchResults(String html) {
    final rows = <BastionSearchRow>[];
    for (final rowMatch in RegExp(
      r'<tr\b[^>]*>(.*?)</tr>',
      caseSensitive: false,
      dotAll: true,
    ).allMatches(html)) {
      final rowHtml = rowMatch[1]!;
      final cells = _cellsOf(rowHtml, 'td');
      if (cells.length < 5) continue;
      final text = [for (final c in cells) _cellText(c)];
      while (text.length < 10) {
        text.add('');
      }
      final name = text[2];
      final memberId = text[3].replaceAll(RegExp(r'\s+'), '');
      if (memberId.isEmpty || memberId.toLowerCase() == 'memberid') continue;
      if (name.isEmpty) continue;
      final relation = cleanValue(text[7]);
      final isSelf =
          relation != null &&
          const {'self', 'principal'}.contains(relation.toLowerCase());
      final active = text[8].trim().toLowerCase();
      final payer = cleanValue(text[6]);
      final corporate = cleanValue(text[5]);
      final summary = RegExp(
        r'''href\s*=\s*["']([^"']*view_member_summary\.html[^"']*)["']''',
        caseSensitive: false,
      ).firstMatch(rowHtml)?.group(1);
      rows.add(
        BastionSearchRow(
          HmoMember(
            hmo: 'bastion',
            memberId: memberId,
            name: titleCase(name),
            dateOfBirth: toDdMmYyyy(text[4]),
            relationship: relation == null
                ? null
                : (isSelf ? 'Principal' : titleCase(relation)),
            status: switch (active) {
              'yes' || 'active' => 'eligible',
              'no' || 'inactive' => 'not eligible',
              _ => 'on list',
            },
            familyId: memberId,
            dependantNo: isSelf ? 0 : null,
            employer: corporate == null ? null : titleCase(corporate),
            extra: {
              if (payer != null &&
                  payer.toLowerCase() != corporate?.toLowerCase())
                'Payer': titleCase(payer),
            },
          ),
          summary?.replaceAll('&amp;', '&'),
        ),
      );
    }
    return rows;
  }

  /// "01-Jan-2026" / "Jan 1, 2026" -> dd/mm/yyyy; other formats go through
  /// [toDdMmYyyy].
  static String? benefitDate(String? raw) {
    final s = cleanValue(raw);
    if (s == null) return null;
    const months = [
      'jan', 'feb', 'mar', 'apr', 'may', 'jun',
      'jul', 'aug', 'sep', 'oct', 'nov', 'dec',
    ];
    final dmy = RegExp(
      r'^(\d{1,2})[- ]([A-Za-z]{3,9})[- ](\d{4})$',
    ).firstMatch(s);
    if (dmy != null) {
      final m = months.indexOf(dmy[2]!.substring(0, 3).toLowerCase());
      if (m >= 0) {
        return '${dmy[1]!.padLeft(2, '0')}/'
            '${(m + 1).toString().padLeft(2, '0')}/${dmy[3]}';
      }
    }
    final mdy = RegExp(
      r'^([A-Za-z]{3,9})\s+(\d{1,2}),?\s+(\d{4})$',
    ).firstMatch(s);
    if (mdy != null) {
      final m = months.indexOf(mdy[1]!.substring(0, 3).toLowerCase());
      if (m >= 0) {
        return '${mdy[2]!.padLeft(2, '0')}/'
            '${(m + 1).toString().padLeft(2, '0')}/${mdy[3]}';
      }
    }
    return toDdMmYyyy(s);
  }

  /// Label -> value pairs from a summary page: two-cell table rows and
  /// definition lists. Keys keep the portal's wording, cleaned.
  static Map<String, String> labelValues(String html) {
    final out = <String, String>{};
    void add(String label, String value) {
      final k = cleanText(label).replaceAll(RegExp(r'[:：]\s*$'), '');
      final v = cleanValue(value);
      if (k.isEmpty || k.length > 60 || v == null) return;
      out.putIfAbsent(k, () => v);
    }

    for (final rowMatch in RegExp(
      r'<tr\b[^>]*>(.*?)</tr>',
      caseSensitive: false,
      dotAll: true,
    ).allMatches(html)) {
      final cells = [
        ..._cellsOf(rowMatch[1]!, 'th'),
        ..._cellsOf(rowMatch[1]!, 'td'),
      ];
      // A label/value row has exactly two cells; wider rows are tables of
      // benefits, whose first two cells are not a label and its value.
      final tds = _cellsOf(rowMatch[1]!, 'td');
      final pair = tds.length == 2
          ? tds
          : (cells.length == 2 ? cells : const <String>[]);
      if (pair.length == 2) add(_cellText(pair[0]), _cellText(pair[1]));
    }
    final terms = _cellsOf(html, 'dt');
    final defs = _cellsOf(html, 'dd');
    for (var i = 0; i < terms.length && i < defs.length; i++) {
      add(_cellText(terms[i]), _cellText(defs[i]));
    }
    return out;
  }

  static String? _pick(Map<String, String> pairs, List<String> needles) {
    for (final needle in needles) {
      for (final e in pairs.entries) {
        if (e.key.toLowerCase().contains(needle)) return e.value;
      }
    }
    return null;
  }

  /// Plan, policy dates and limits from view_member_summary.html. Unknown
  /// labels are ignored rather than shown raw, so portal layout changes
  /// degrade to the plain eligibility row instead of garbled details.
  static BastionBenefit parseBenefitSummary(String html) {
    final pairs = labelValues(html);
    if (pairs.isEmpty) return const BastionBenefit();
    final plan = cleanValue(
      _pick(pairs, ['plan name', 'plan', 'package', 'scheme']),
    );
    final starts = benefitDate(
      _pick(pairs, [
        'policy start',
        'start date',
        'effective date',
        'commencement',
        'valid from',
      ]),
    );
    final ends = benefitDate(
      _pick(pairs, [
        'policy end',
        'end date',
        'expiry',
        'expiration',
        'valid to',
        'valid till',
        'renewal date',
      ]),
    );
    final extra = <String, String>{};
    void keep(String label, List<String> needles) {
      final v = cleanValue(_pick(pairs, needles));
      if (v != null) extra[label] = v;
    }

    keep('Annual limit', ['annual limit', 'total limit', 'benefit limit']);
    keep('Remaining', [
      'remaining',
      'balance',
      'available limit',
      'limit left',
    ]);
    keep('Used', ['utilised', 'utilized', 'amount used', 'claims paid']);
    keep('Network', ['network', 'provider network', 'hospital category']);
    keep('Policy status', ['policy status', 'member status', 'status']);
    return BastionBenefit(
      plan: plan == null ? null : titleCase(plan),
      coverStarts: starts,
      coverEnds: ends,
      extra: extra,
    );
  }

  /// [member] with the benefit-summary details folded in.
  static HmoMember withBenefit(HmoMember member, BastionBenefit benefit) =>
      HmoMember(
        hmo: member.hmo,
        memberId: member.memberId,
        name: member.name,
        sex: member.sex,
        dateOfBirth: member.dateOfBirth,
        relationship: member.relationship,
        plan: benefit.plan ?? member.plan,
        status: member.status,
        coverEnds: benefit.coverEnds ?? member.coverEnds,
        notes: member.notes,
        photoUrl: member.photoUrl,
        photoHeaders: member.photoHeaders,
        photoBytes: member.photoBytes,
        familyId: member.familyId,
        dependantNo: member.dependantNo,
        phones: member.phones,
        emails: member.emails,
        address: member.address,
        employer: member.employer,
        primaryProvider: member.primaryProvider,
        coverStarts: benefit.coverStarts ?? member.coverStarts,
        extra: {...member.extra, ...benefit.extra},
      );
}
