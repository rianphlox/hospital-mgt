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

// Sanitized fixture in the live summary layout: rows of three
// label/value pairs (Personal / Address / Policy Details).
const _summaryHtml = '''
<html><body>
<table>
  <tr><th colspan="6">Personal Details</th></tr>
  <tr>
    <td>Name</td><td>EXAMPLE PERSON</td>
    <td>Policy Holder</td><td>Example Ltd</td>
    <td>Member ID</td><td>100000001</td>
  </tr>
  <tr>
    <td>Phone No.</td><td>08030000000</td>
    <td>Gender</td><td>Female</td>
    <td>DOB</td><td>15/01/1990</td>
  </tr>
  <tr>
    <td>Age</td><td>36</td>
    <td>E-mail</td><td>person@example.com</td>
    <td>National ID</td><td>12345678901</td>
  </tr>
  <tr>
    <td>Relation</td><td>Self</td>
    <td>Class of Hospitalization</td><td></td>
    <td>Network</td><td>SMART NETWORK</td>
  </tr>
  <tr>
    <td>NIN Number</td><td>98765432109</td>
    <td>Location</td><td>Example Town</td>
    <td>Status of Member</td><td>Member Is Active</td>
  </tr>
  <tr><td>Address</td><td colspan="5">My residential address</td></tr>
</table>
<table>
  <tr><th colspan="6">Address Details</th></tr>
  <tr>
    <td>Address</td><td>1 Example Street, Example City</td>
    <td>City</td><td>Example City</td>
    <td>Country</td><td>Nigeria</td>
  </tr>
</table>
<table>
  <tr><th colspan="6">Policy Details</th></tr>
  <tr>
    <td>Annual Limit</td><td>900,000.00</td>
    <td>Remaining Balance</td><td>850,000.00</td>
    <td></td><td></td>
  </tr>
  <tr>
    <td>Policy Number</td><td>G-000-000</td>
    <td>Policy Type</td><td>Corporate</td>
    <td>Registration Date</td><td>02/06/2026</td>
  </tr>
  <tr>
    <td>Policy Effective Date</td><td>16/03/2026</td>
    <td>Policy End Date</td><td>12/03/2027</td>
    <td>Plan Name</td><td>FLEXICARE CLASSIC</td>
  </tr>
  <tr>
    <td>Member Effective Date</td><td>02/06/2026</td>
    <td>Member End Date</td><td>12/03/2027</td>
    <td>Marital Status</td><td>Married</td>
  </tr>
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
    expect(BastionClient.searchForm('Example')['search_page'], 'Admin');
    expect(BastionClient.searchForm('Example')['search_member'], 'Search');
    expect(BastionClient.searchForm('Example').length, 5);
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

  test('member summary parses personal, address and policy details', () {
    final benefit = BastionClient.parseBenefitSummary(_summaryHtml);
    expect(benefit.sex, 'Female');
    expect(benefit.dateOfBirth, '15/01/1990');
    expect(benefit.relationship, 'Principal');
    expect(benefit.status, 'eligible');
    expect(benefit.phones, ['08030000000']);
    expect(benefit.emails, ['person@example.com']);
    // The real Address Details value, not the placeholder.
    expect(benefit.address, '1 Example Street, Example City');
    expect(benefit.employer, 'Example Ltd');
    expect(benefit.plan, 'Flexicare Classic');
    // Member cover dates, not the policy's.
    expect(benefit.coverStarts, '02/06/2026');
    expect(benefit.coverEnds, '12/03/2027');
    expect(benefit.extra['Annual limit'], '900,000.00');
    expect(benefit.extra['Remaining'], '850,000.00');
    expect(benefit.extra['Network'], 'Smart Network');
    expect(benefit.extra['Policy type'], 'Corporate');
    expect(benefit.extra['Age'], '36');
    expect(benefit.extra['Marital status'], 'Married');
    expect(benefit.extra['Location'], 'Example Town');
    // National ID / NIN / policy number never carried over.
    expect(benefit.extra.values, isNot(contains('12345678901')));
    expect(benefit.extra.values, isNot(contains('98765432109')));
    expect(benefit.extra.values, isNot(contains('G-000-000')));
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
    expect(merged.sex, 'Female');
    expect(merged.phones, ['08030000000']);
    expect(merged.address, '1 Example Street, Example City');
    expect(merged.coverStarts, '02/06/2026');
    expect(merged.coverEnds, '12/03/2027');
    expect(merged.extra['Annual limit'], '900,000.00');
    expect(merged.extra['Remaining'], '850,000.00');
    expect(merged.status, 'eligible');
    expect(merged.hasDetails, isTrue);
  });
  test('benefit dates accept the portal formats', () {
    expect(BastionClient.benefitDate('2026-12-31'), '31/12/2026');
    expect(BastionClient.benefitDate('1 Jan 2026'), '01/01/2026');
    expect(BastionClient.benefitDate('Jan 1, 2026'), '01/01/2026');
    expect(BastionClient.benefitDate(''), isNull);
    expect(BastionClient.benefitDate(null), isNull);
  });
}
