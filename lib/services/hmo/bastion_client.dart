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

/// What the member-summary page adds to a member: the same details the
/// other HMOs return (sex, phone, email, address, plan, cover dates)
/// plus label -> value extras (annual limit, remaining balance,
/// network, ...). National ID / NIN are deliberately never carried.
class BastionBenefit {
  final String? sex;
  final String? dateOfBirth;
  final String? relationship;
  final String? plan;

  /// 'eligible' / 'not eligible' from "Status of Member", when shown.
  final String? status;
  final String? coverStarts;
  final String? coverEnds;
  final List<String> phones;
  final List<String> emails;
  final String? address;
  final String? employer;
  final String? primaryProvider;
  final Map<String, String> extra;
  const BastionBenefit({
    this.sex,
    this.dateOfBirth,
    this.relationship,
    this.plan,
    this.status,
    this.coverStarts,
    this.coverEnds,
    this.phones = const [],
    this.emails = const [],
    this.address,
    this.employer,
    this.primaryProvider,
    this.extra = const {},
  });

  bool get isEmpty =>
      sex == null &&
      dateOfBirth == null &&
      relationship == null &&
      plan == null &&
      status == null &&
      coverStarts == null &&
      coverEnds == null &&
      phones.isEmpty &&
      emails.isEmpty &&
      address == null &&
      employer == null &&
      primaryProvider == null &&
      extra.isEmpty;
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
/// Search posts the eligibility form itself with its exact fields
/// (request_type=1, search_type=member_id|member_name, search_text,
/// search_page=Admin, search_member=Search) and parses its HTML table:
/// S.No | Member Photo | Member Name | Member ID | Date Of Birth |
/// Corporate Name | Payer | Relation | Active (Yes/No) | Benefit Summary
/// link, fetching the benefit summary for the first few matches. The
/// portal AJAX endpoint search_memberss_dtls.html is deliberately NOT
/// used: live testing showed it ignores stext and returns an unrelated
/// member.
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

  /// The eligibility search form, exact field names/values verified live.
  static Map<String, String> searchForm(String query) {
    final q = query.trim();
    return {
      'request_type': '1',
      'search_type': isMemberIdQuery(q) ? 'member_id' : 'member_name',
      'search_text': q,
      'search_page': 'Admin',
      'search_member': 'Search',
    };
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

  Future<List<BastionSearchRow>> _searchRows(
    _BastionSession s,
    String query,
  ) async {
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
      throw HmoPortalError('Bastion portal error (exited)');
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
    return rows;
  }

  @override
  Future<HmoSearchResult> search(Object session, String query) async {
    final s = session as _BastionSession;
    var rows = await _searchRows(s, query);
    final phrase = query.trim().replaceAll(RegExp(r'\s+'), ' ');
    final words = phrase
        .toUpperCase()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    final multiName = !isMemberIdQuery(query) && words.length >= 2;

    // All fallback searches use this same session; none of them logs in.
    if (multiName) {
      final merged = <String, BastionSearchRow>{};
      void add(List<BastionSearchRow> found) {
        for (final row in found) {
          if (!words.every(row.member.name.toUpperCase().contains)) continue;
          final id = row.member.memberId
              .replaceAll(RegExp(r'\s+'), '')
              .toUpperCase();
          final key = id.isNotEmpty ? id : row.member.name.toUpperCase();
          final cur = merged[key];
          if (cur == null ||
              (cur.member.status == 'not eligible' &&
                  row.member.status != 'not eligible')) {
            merged[key] = row;
          }
        }
      }

      bool needMore() => needsMoreHmoMatches(
        merged.values.map((row) => row.member.status != 'not eligible'),
      );

      add(rows);
      final tried = <String>{phrase.toUpperCase()};
      final reversed = phrase.split(' ').reversed.join(' ');
      if (needMore() && tried.add(reversed.toUpperCase())) {
        add(await _searchRows(s, reversed));
      }
      if (needMore()) {
        final longest = hmoLongestWords(phrase.split(' '), 1);
        if (longest.isNotEmpty && tried.add(longest.first.toUpperCase())) {
          add(await _searchRows(s, longest.first));
        }
      }
      final all = merged.values.toList();
      rows = [
        ...all.where((row) => row.member.status != 'not eligible'),
        ...all.where((row) => row.member.status == 'not eligible'),
      ];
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
    final deduped = deduplicateHmoMembers(members);
    return HmoSearchResult(
      multiName ? activeHmoMembersFirst(deduped, words) : deduped,
    );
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
      'jan',
      'feb',
      'mar',
      'apr',
      'may',
      'jun',
      'jul',
      'aug',
      'sep',
      'oct',
      'nov',
      'dec',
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

  /// Label -> value pairs from a summary page. The portal lays Personal /
  /// Address / Policy Details out as rows of label/value cell pairs —
  /// usually three pairs (six cells) per row, sometimes one or two.
  /// Wider rows are data tables (authorizations, claims, benefit limits),
  /// whose cells are not labels and values, so they are skipped. First
  /// occurrence of a label wins (the current Policy Details come before
  /// the OLD Policy Details), except Address: the Personal Details copy
  /// is often a placeholder ("My residential address") and the real one
  /// is under Address Details, so a longer later value replaces it.
  /// Keys keep the portal's wording, cleaned.
  static Map<String, String> labelValues(String html) {
    final cleaned = html
        .replaceAll(RegExp(r'<!--.*?-->', dotAll: true), ' ')
        .replaceAll(
          RegExp(
            r'<(script|style)\b[^>]*>.*?</\1>',
            caseSensitive: false,
            dotAll: true,
          ),
          ' ',
        );
    final out = <String, String>{};
    void add(String label, String value) {
      final k = cleanText(label).replaceAll(RegExp(r'[:：]\s*$'), '');
      final v = cleanValue(value);
      if (k.isEmpty || k.length > 60 || v == null) return;
      final existing = out[k];
      if (existing == null) {
        out[k] = v;
      } else if (k.toLowerCase() == 'address' && v.length > existing.length) {
        out[k] = v;
      }
    }

    for (final rowMatch in RegExp(
      r'<tr\b[^>]*>(.*?)</tr>',
      caseSensitive: false,
      dotAll: true,
    ).allMatches(cleaned)) {
      final tds = _cellsOf(rowMatch[1]!, 'td');
      if (tds.length != 2 && tds.length != 4 && tds.length != 6) continue;
      for (var i = 0; i + 1 < tds.length; i += 2) {
        add(_cellText(tds[i]), _cellText(tds[i + 1]));
      }
    }
    final terms = _cellsOf(cleaned, 'dt');
    final defs = _cellsOf(cleaned, 'dd');
    for (var i = 0; i < terms.length && i < defs.length; i++) {
      add(_cellText(terms[i]), _cellText(defs[i]));
    }
    return out;
  }

  /// Value for an exact label (case-insensitive), or null.
  static String? _exact(Map<String, String> pairs, List<String> labels) {
    for (final label in labels) {
      for (final e in pairs.entries) {
        if (e.key.toLowerCase() == label) return e.value;
      }
    }
    return null;
  }

  static String? _pick(Map<String, String> pairs, List<String> needles) {
    for (final needle in needles) {
      for (final e in pairs.entries) {
        if (e.key.toLowerCase().contains(needle)) return e.value;
      }
    }
    return null;
  }

  /// Personal, address and policy details from view_member_summary.html,
  /// mapped onto the same fields the other HMO clients fill. Unknown
  /// labels are ignored rather than shown raw, so portal layout changes
  /// degrade to the plain eligibility row instead of garbled details.
  /// National ID / NIN / policy number are never carried over.
  static BastionBenefit parseBenefitSummary(String html) {
    final pairs = labelValues(html);
    if (pairs.isEmpty) return const BastionBenefit();

    String? exact(List<String> labels) => cleanValue(_exact(pairs, labels));
    String? pick(List<String> needles) => cleanValue(_pick(pairs, needles));

    final sex = exact(['gender', 'sex']);
    final relation = exact(['relation', 'relationship']);
    final isSelf =
        relation != null &&
        const {'self', 'principal'}.contains(relation.toLowerCase());
    final memberStatus = exact(['status of member', 'member status']);
    final statusText = memberStatus?.toLowerCase() ?? '';
    final status = statusText.isEmpty
        ? null
        : (statusText.contains('inactive') ||
                  statusText.contains('not active') ||
                  statusText.contains('expired') ||
                  statusText.contains('deleted')
              ? 'not eligible'
              : statusText.contains('active')
              ? 'eligible'
              : null);
    final plan = exact(['plan name']) ?? pick(['plan', 'package', 'scheme']);
    // The member's own cover dates, not the policy's.
    final starts = benefitDate(
      exact(['member effective date']) ??
          pick([
            'policy effective date',
            'policy start',
            'start date',
            'effective date',
            'commencement',
            'valid from',
          ]),
    );
    final ends = benefitDate(
      exact(['member end date']) ??
          pick([
            'policy end date',
            'policy end',
            'end date',
            'expiry',
            'expiration',
            'valid to',
            'valid till',
            'renewal date',
          ]),
    );
    final city = exact(['city']);
    var address = exact(['address']);
    if (address != null &&
        address.toLowerCase().contains('my residential address')) {
      address = null;
    }
    if (address != null &&
        city != null &&
        !address.toLowerCase().contains(city.toLowerCase())) {
      address = '$address, $city';
    }
    final employer = exact(['policy holder', 'corporate name', 'employer']);
    final provider = exact([
      'primary provider',
      'primary hospital',
      'hospital',
      'provider',
      'hcp',
    ]);

    final extra = <String, String>{};
    void keep(String label, String? value) {
      final v = cleanValue(value);
      if (v != null) extra[label] = v;
    }

    keep(
      'Annual limit',
      exact(['annual limit']) ?? pick(['total limit', 'benefit limit']),
    );
    keep(
      'Remaining',
      exact(['remaining balance']) ??
          pick(['remaining', 'available limit', 'limit left']),
    );
    keep('Used', pick(['utilised', 'utilized', 'amount used', 'claims paid']));
    final network = exact(['network']);
    keep('Network', network == null ? null : titleCase(network));
    keep('Policy type', exact(['policy type']));
    keep('Age', exact(['age']));
    keep('Marital status', exact(['marital status']));
    keep('Location', exact(['location']));
    keep('Class of hospitalization', exact(['class of hospitalization']));
    keep('Pre-existing condition', exact(['pre-existing condition']));
    keep('Genotype', exact(['genotype']));
    keep('Blood group', exact(['blood group']));
    if (status == null) {
      keep('Policy status', pick(['policy status', 'status']));
    }
    return BastionBenefit(
      sex: sex == null ? null : titleCase(sex),
      dateOfBirth: benefitDate(exact(['dob', 'date of birth'])),
      relationship: relation == null
          ? null
          : (isSelf ? 'Principal' : titleCase(relation)),
      plan: plan == null ? null : titleCase(plan),
      status: status,
      coverStarts: starts,
      coverEnds: ends,
      phones: uniqueValues([
        cleanPhone(exact(['phone no.', 'phone no', 'phone', 'mobile'])),
        cleanPhone(
          exact(['alternate phone', 'phone 2', 'other phone', 'telephone']),
        ),
      ]),
      emails: uniqueValues([
        cleanEmail(exact(['e-mail', 'email', 'email address'])),
      ]),
      address: address,
      employer: employer == null ? null : titleCase(employer),
      primaryProvider: provider == null ? null : titleCase(provider),
      extra: extra,
    );
  }

  /// [member] with the member-summary details folded in. Summary values
  /// win where the eligibility row has nothing (sex, phone, ...); the
  /// row's own name/ID/status stand unless the summary contradicts the
  /// status (e.g. member since expired).
  static HmoMember withBenefit(HmoMember member, BastionBenefit benefit) =>
      HmoMember(
        hmo: member.hmo,
        memberId: member.memberId,
        name: member.name,
        sex: benefit.sex ?? member.sex,
        dateOfBirth: benefit.dateOfBirth ?? member.dateOfBirth,
        relationship: benefit.relationship ?? member.relationship,
        plan: benefit.plan ?? member.plan,
        status: benefit.status ?? member.status,
        coverEnds: benefit.coverEnds ?? member.coverEnds,
        notes: member.notes,
        photoUrl: member.photoUrl,
        photoHeaders: member.photoHeaders,
        photoBytes: member.photoBytes,
        familyId: member.familyId,
        dependantNo: member.dependantNo,
        phones: benefit.phones.isNotEmpty ? benefit.phones : member.phones,
        emails: benefit.emails.isNotEmpty ? benefit.emails : member.emails,
        address: benefit.address ?? member.address,
        employer: benefit.employer ?? member.employer,
        primaryProvider: benefit.primaryProvider ?? member.primaryProvider,
        coverStarts: benefit.coverStarts ?? member.coverStarts,
        extra: {...member.extra, ...benefit.extra},
      );
}
