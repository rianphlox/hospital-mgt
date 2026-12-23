/// Standalone live test of the Bastion Health HMO verification client —
/// the exact BastionClient the CrownLog app uses, with no Flutter involved.
/// If this passes, the same login + search code should work in the app.
///
/// Run from the repo root:
///
///   BASTION_USER=<username> BASTION_PASSWORD=<password> \
///     dart run tool/test_bastion.dart 100383199
///
/// The member ID/name can also come from BASTION_TEST_QUERY.
/// Credentials are read from the environment only — never hardcode them,
/// and this script never prints the password.
///
/// Exit codes: 0 = PASS (member found), 1 = FAIL (login/search error or
/// no match), 2 = usage/config error.
import 'dart:io';

import '../lib/services/hmo/bastion_client.dart';
import '../lib/services/hmo/hmo_client.dart';

Future<void> main(List<String> args) async {
  final query = args.isNotEmpty
      ? args.join(' ').trim()
      : (Platform.environment['BASTION_TEST_QUERY'] ?? '').trim();
  final user = Platform.environment['BASTION_USER'] ?? '';
  final password = Platform.environment['BASTION_PASSWORD'] ?? '';

  if (query.isEmpty || user.isEmpty || password.isEmpty) {
    stderr.writeln(
      'FAIL (config): missing '
      '${[if (query.isEmpty) 'member ID argument (or BASTION_TEST_QUERY)', if (user.isEmpty) 'BASTION_USER', if (password.isEmpty) 'BASTION_PASSWORD'].join(', ')}.',
    );
    stderr.writeln(
      'Usage: BASTION_USER=<username> '
      'BASTION_PASSWORD=<password> '
      'dart run tool/test_bastion.dart <member-id-or-name>',
    );
    exitCode = 2;
    return;
  }

  final client = BastionClient();
  try {
    stdout.writeln('Logging in to Bastion portal as $user ...');
    final session = await client.login(HmoCredentials(user, password));
    stdout.writeln('Login OK. Searching for "$query" ...');
    final result = await client.search(session, query);

    if (result.notice != null) stdout.writeln('Notice: ${result.notice}');
    if (result.records.isEmpty) {
      stdout.writeln(
        'FAIL: no member found for "$query" '
        '(login worked, search returned nothing).',
      );
      exitCode = 1;
      return;
    }

    for (final m in result.records) {
      stdout.writeln('---');
      stdout.writeln('Name:   ${m.name}');
      stdout.writeln('ID:     ${m.memberId}');
      stdout.writeln('Status: ${m.status}');
      if (m.sex != null) stdout.writeln('Sex:    ${m.sex}');
      if (m.dateOfBirth != null) stdout.writeln('DOB:    ${m.dateOfBirth}');
      if (m.plan != null) stdout.writeln('Plan:   ${m.plan}');
      if (m.phones.isNotEmpty) {
        stdout.writeln('Phones: ${m.phones.join(', ')}');
      }
      if (m.emails.isNotEmpty) {
        stdout.writeln('Emails: ${m.emails.join(', ')}');
      }
      if (m.address != null) stdout.writeln('Address: ${m.address}');
      if (m.primaryProvider != null) {
        stdout.writeln('Provider: ${m.primaryProvider}');
      }
      if (m.relationship != null) {
        stdout.writeln('Relation: ${m.relationship}');
      }
      if (m.employer != null) stdout.writeln('Employer: ${m.employer}');
      if (m.coverStarts != null || m.coverEnds != null) {
        stdout.writeln(
          'Cover:  ${m.coverStarts ?? '?'} - '
          '${m.coverEnds ?? '?'}',
        );
      }
      m.extra.forEach((k, v) => stdout.writeln('$k: $v'));
    }
    stdout.writeln('---');
    stdout.writeln(
      'PASS: Bastion login + search works '
      '(${result.records.length} record(s)'
      '${result.total != null ? ', total ${result.total}' : ''}). '
      'This is the same client code the app uses.',
    );
  } on HmoLoginFailed catch (e) {
    stdout.writeln('FAIL: $e');
    exitCode = 1;
  } on HmoSessionExpired catch (e) {
    stdout.writeln('FAIL: $e');
    exitCode = 1;
  } on HmoPortalError catch (e) {
    stdout.writeln('FAIL: $e');
    exitCode = 1;
  } catch (e) {
    stdout.writeln('FAIL: unexpected error: $e');
    exitCode = 1;
  }
}
