import 'package:crownlog_flutter/services/hmo/bastion_client.dart';
import 'package:flutter_test/flutter_test.dart';

// Sanitized fixture in the shape of the Bastion eligibility results table:
// S.No | Member Photo | Member Name | Member ID | Date Of Birth |
// Corporate Name | Payer | Relation | Active | Benefit Summary.
const _resultsHtml = '''
<html><body>
<table>
  <tr>
    <th>S.No</th><th>Member Photo</th><th>Member Name</th><th>Member ID</th>
    <th>Date Of Birth</th><th>Corporate Name</th><th>Payer</th>
    <th>Relation</th><th>Active</th><th>Benefit Summary</th>
  </tr>
  <tr>
    <td>1</td>
    <td><img src="/admin/images/member.jpg"></td>
    <td>EXAMPLE PERSON</td>
    <td>100000001</td>
    <td>1990-01-15</td>
    <td>Example Ltd</td>
    <td>Example Ltd</td>
    <td>Self</td>
    <td>Yes</td>
    <td><a href="view_member_summary.html?action=view&amp;member_id=42&amp;ms_id=7">View</a></td>
  </tr>
  <tr>
    <td>2</td>
    <td></td>
    <td>EXAMPLE SPOUSE</td>
    <td>100000002</td>
    <td>1992-06-20</td>
    <td>Example Ltd</td>
    <td>Other Payer</td>
    <td>Spouse</td>
    <td>No</td>
    <td></td>
  </tr>
  <tr><td colspan="10">No more records</td></tr>
</table>
</body></html>
''';

const _summaryHtml = '''
<html><body>
<table>
  <tr><td>Plan Name</td><td>FLEXICARE CLASSIC</td></tr>
  <tr><td>Annual Limit</td><td>900,000</td></tr>
  <tr><td>Remaining Balance</td><td>850,000</td></tr>
  <tr><td>Policy Start Date</td><td>01-Jan-2026</td></tr>
  <tr><td>Policy End Date</td><td>2026-12-31</td></tr>
  <tr><td>Network</td><td>Classic Network</td></tr>
  <tr><td>Status</td><td>Active</td></tr>
</table>
<table>
  <tr><th>Benefit</th><th>Limit</th><th>Used</th></tr>
  <tr><td>Outpatient</td><td>100,000</td><td>5,000</td></tr>
</table>
</body></html>
''';

void main() {
  test('numeric query searches by member ID, name query by name', () {
    expect(BastionClient.isMemberIdQuery('100000001'), isTrue);
    expect(BastionClient.isMemberIdQuery('Example Person'), isFalse);
    expect(BastionClient.searchForm('100000001')['search_type'], 'member_id');
    expect(BastionClient.searchForm('Example')['search_type'], 'member_name');
    expect(BastionClient.searchForm('Example')['search_text'], 'Example');
    expect(BastionClient.searchForm('Example')['request_type'], '1');
  });

  test('eligibility table rows parse into members', () {
    final rows = BastionClient.parseSearchResults(_resultsHtml);
    expect(rows, hasLength(2));

    final principal = rows.first.member;
    expect(principal.hmo, 'bastion');
    expect(principal.memberId, '100000001');
    expect(principal.name, 'Example Person');
    expect(principal.dateOfBirth, '15/01/1990');
    expect(principal.relationship, 'Principal');
    expect(principal.isPrincipal, isTrue);
    expect(principal.status, 'eligible');
    expect(principal.employer, 'Example Ltd');
    // Payer equals the corporate name, so it is not repeated as an extra.
    expect(principal.extra, isEmpty);
    expect(
      rows.first.summaryPath,
      'view_member_summary.html?action=view&member_id=42&ms_id=7',
    );

    final spouse = rows.last.member;
    expect(spouse.relationship, 'Spouse');
    expect(spouse.status, 'not eligible');
    expect(spouse.extra['Payer'], 'Other Payer');
    expect(rows.last.summaryPath, isNull);
  });

  test('empty results page is recognised, other pages are not', () {
    expect(
      BastionClient.looksLikeResultsPage('<p>No record found</p>'),
      isTrue,
    );
    expect(BastionClient.looksLikeResultsPage('<p>Welcome</p>'), isFalse);
    expect(BastionClient.parseSearchResults('<p>Welcome</p>'), isEmpty);
  });

  test('benefit summary parses plan, dates and limits', () {
    final benefit = BastionClient.parseBenefitSummary(_summaryHtml);
    expect(benefit.plan, 'Flexicare Classic');
    expect(benefit.coverStarts, '01/01/2026');
    expect(benefit.coverEnds, '31/12/2026');
    expect(benefit.extra['Annual limit'], '900,000');
    expect(benefit.extra['Remaining'], '850,000');
    expect(benefit.extra['Network'], 'Classic Network');
    expect(benefit.extra['Policy status'], 'Active');
    // The wide benefits table must not leak in as label/value pairs.
    expect(benefit.extra.values, isNot(contains('Outpatient')));
  });

  test('benefit details fold into the member', () {
    final member = BastionClient.parseSearchResults(_resultsHtml).first.member;
    final merged = BastionClient.withBenefit(
      member,
      BastionClient.parseBenefitSummary(_summaryHtml),
    );
    expect(merged.plan, 'Flexicare Classic');
    expect(merged.coverStarts, '01/01/2026');
    expect(merged.coverEnds, '31/12/2026');
    expect(merged.extra['Annual limit'], '900,000');
    expect(merged.status, 'eligible');
    expect(merged.hasDetails, isTrue);
  });

  test('ajax payload and JSON results parse', () {
    expect(BastionClient.ajaxForm('100000001'), {
      'stext': '100000001',
      'stype': 'member_id',
    });
    expect(BastionClient.ajaxForm('Example')['stype'], 'member_name');
    final members = BastionClient.parseAjaxResults(
      '[{"success":1,"member_dtls":[{"mm_name":"EXAMPLE",'
      '"fathers_name":"","grandfathers_name":null,'
      '"family_name":"PERSON","mm_member_id":"100000001",'
      '"mm_dob":"1990-01-15","group_name":"Example Ltd","ms_id":7}]}]',
    );
    expect(members, hasLength(1));
    expect(members!.first.name, 'Example Person');
    expect(members.first.status, 'eligible');
    expect(members.first.dateOfBirth, '15/01/1990');
    expect(members.first.employer, 'Example Ltd');
    // success 0 is a real empty answer; junk means use the HTML fallback.
    expect(BastionClient.parseAjaxResults('[{"success":0}]'), isEmpty);
    expect(BastionClient.parseAjaxResults('<html>hi</html>'), isNull);
  });

  test('benefit dates accept the portal formats', () {
    expect(BastionClient.benefitDate('2026-12-31'), '31/12/2026');
    expect(BastionClient.benefitDate('1 Jan 2026'), '01/01/2026');
    expect(BastionClient.benefitDate('Jan 1, 2026'), '01/01/2026');
    expect(BastionClient.benefitDate(''), isNull);
    expect(BastionClient.benefitDate(null), isNull);
  });
}
