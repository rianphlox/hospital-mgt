import 'package:crownlog_flutter/models/hmo_models.dart';
import 'package:crownlog_flutter/services/hmo_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('PHML family groups under one NHIS number', () {
    final r = HmoLookupResult.fromJson({
      'hmo': 'phml',
      'label': 'PHML',
      'total': 3,
      'notice': 'list',
      'results': [
        {
          'hmo': 'phml',
          'memberId': '111',
          'name': 'A',
          'relationship': 'Principal',
          'status': 'on list',
        },
        {
          'hmo': 'phml',
          'memberId': '111',
          'name': 'B',
          'relationship': 'Spouse',
          'status': 'on list',
        },
        {
          'hmo': 'phml',
          'memberId': '222',
          'name': 'C',
          'status': 'on list',
          'coverEnds': null,
        },
      ],
    });
    expect(r.results.length, 3);
    expect(r.byMemberId.keys, ['111', '222']);
    expect(r.byMemberId['111']!.map((m) => m.relationship), [
      'Principal',
      'Spouse',
    ]);
    expect(r.results.last.coverEnds, isNull);
  });

  test('THT eligible record parses', () {
    final m = HmoMember.fromJson({
      'hmo': 'tht',
      'memberId': 'AF1_4',
      'name': 'X',
      'status': 'eligible',
      'coverEnds': '30/11/2026',
      'plan': 'FHIS Plan',
    });
    expect(m.status, 'eligible');
    expect(m.coverEnds, '30/11/2026');
  });

  test('families: principal first, dependants by number', () {
    HmoMember m(String id, String name, int? dep, {String? fam}) => HmoMember(
      hmo: 'tht',
      memberId: id,
      name: name,
      status: 'on list',
      familyId: fam,
      dependantNo: dep,
    );
    final r = HmoLookupResult(
      hmo: 'tht',
      label: 'THT',
      total: 5,
      results: [
        m('F1-02', 'Child', 2, fam: 'F1'),
        m('X9', 'Loner', null),
        m('F1-00', 'Parent', 0, fam: 'F1'),
        m('F1-01', 'Spouse', 1, fam: 'F1'),
        m('F2-03', 'Dependant only', 3, fam: 'F2'),
      ],
    );
    final f = r.families;
    expect(f.map((x) => x.id), ['F1', 'X9', 'F2']);
    expect(f[0].principal!.name, 'Parent');
    expect(f[0].dependants.map((x) => x.name), ['Spouse', 'Child']);
    expect(f[0].everyone, hasLength(3));
    expect(f[1].principal, isNull);
    expect(f[2].principal, isNull);
    expect(f[2].dependants.single.name, 'Dependant only');
  });

  test('All HMOs merge keeps members, totals and failure notes', () {
    HmoMember m(String hmo, String id) =>
        HmoMember(hmo: hmo, memberId: id, name: id, status: 'eligible');
    final merged = HmoLookupResult.mergeAll(
      [
        HmoLookupResult(
          hmo: 'tht',
          label: 'THT',
          total: 2,
          results: [m('tht', 'A1')],
          notice: 'showing first match',
        ),
        HmoLookupResult(
          hmo: 'phml',
          label: 'PHML',
          total: 1,
          results: [m('phml', 'B2')],
        ),
      ],
      failures: ['Could not check Hygeia: portal down'],
      checkedAt: DateTime(2026, 12, 19, 13, 5),
    );
    expect(merged.hmo, 'all');
    expect(merged.label, 'All HMOs');
    expect(merged.results.map((x) => x.hmo), ['tht', 'phml']);
    expect(merged.total, 3);
    expect(merged.notice, contains('THT: showing first match'));
    expect(merged.notice, contains('Could not check Hygeia'));
    expect(merged.checkedAt, DateTime(2026, 12, 19, 13, 5));
  });

  test('All HMOs families do not merge across HMOs with the same ID', () {
    HmoMember m(String hmo) => HmoMember(
      hmo: hmo,
      memberId: '111',
      name: hmo,
      status: 'on list',
      familyId: '111',
    );
    final r = HmoLookupResult(
      hmo: 'all',
      label: 'All HMOs',
      total: 2,
      results: [m('tht'), m('phml')],
    );
    expect(r.families, hasLength(2));
    expect(r.families.map((f) => f.id), ['111', '111']);
  });

  test('checkedAt and fromCache parse from JSON', () {
    final r = HmoLookupResult.fromJson({
      'hmo': 'tht',
      'label': 'THT',
      'results': const [],
      'checkedAt': '2026-12-19T13:05:00',
      'fromCache': true,
    });
    expect(r.checkedAt, DateTime(2026, 12, 19, 13, 5));
    expect(r.fromCache, isTrue);
  });

  test('result cache: hit within TTL, expiry, empty not cached', () {
    final cache = HmoResultCache();
    final at = DateTime(2026, 12, 19, 13, 0);
    final result = HmoLookupResult(
      hmo: 'tht',
      label: 'THT',
      total: 1,
      results: const [
        HmoMember(hmo: 'tht', memberId: 'A1', name: 'A', status: 'eligible'),
      ],
      checkedAt: at,
    );
    cache.put('tht:a1', result);
    final hit = cache.get('tht:a1', now: at.add(const Duration(minutes: 9)));
    expect(hit, isNotNull);
    expect(hit!.fromCache, isTrue);
    expect(hit.checkedAt, at);
    expect(
      cache.get('tht:a1', now: at.add(const Duration(minutes: 11))),
      isNull,
    );

    cache.put(
      'tht:none',
      HmoLookupResult(
        hmo: 'tht',
        label: 'THT',
        total: 0,
        results: const [],
        checkedAt: at,
      ),
    );
    expect(cache.get('tht:none', now: at), isNull);
  });

  test('result cache evicts oldest beyond the cap', () {
    final cache = HmoResultCache(maxEntries: 2);
    final at = DateTime(2026, 12, 19, 13, 0);
    HmoLookupResult r(String id) => HmoLookupResult(
      hmo: 'tht',
      label: 'THT',
      total: 1,
      results: [
        HmoMember(hmo: 'tht', memberId: id, name: id, status: 'eligible'),
      ],
      checkedAt: at,
    );
    cache.put('a', r('A'));
    cache.put('b', r('B'));
    cache.put('c', r('C'));
    expect(cache.get('a', now: at), isNull);
    expect(cache.get('b', now: at), isNotNull);
    expect(cache.get('c', now: at), isNotNull);
  });
}
