import 'dart:convert';
import 'dart:io';

import 'package:crownlog_flutter/services/hmo/bastion_client.dart';
import 'package:crownlog_flutter/services/hmo/hmo_client.dart';
import 'package:crownlog_flutter/services/hmo/hygeia_client.dart';
import 'package:crownlog_flutter/services/hmo/phml_client.dart';
import 'package:crownlog_flutter/services/hmo/tht_client.dart';
import 'package:flutter_test/flutter_test.dart';

// Made-up members served by a local fake portal.
typedef _P = ({
  String id,
  String first,
  String middle,
  String last,
  bool active,
});

const _P _inactive = (
  id: '8000001',
  first: 'Lena',
  middle: 'Mirellow',
  last: 'Adewale',
  active: false,
);
const _P _active = (
  id: '8000002',
  first: 'Lena',
  middle: 'Mirellow',
  last: 'Bamidele',
  active: true,
);
const _P _unrelated = (
  id: '8000003',
  first: 'Zainab',
  middle: '',
  last: 'Mirellow',
  active: true,
);
const _P _dependent = (
  id: '8000002',
  first: 'Lena',
  middle: '',
  last: 'Mirellow',
  active: true,
);

void mergedSearchTests() {
  group('merged multi-word search (local fake portal)', () {
    for (final provider in ['hygeia', 'tht', 'bastion', 'phml']) {
      test(
        '$provider adds active fallback matches and lists them first',
        () async {
          final searches = <String>[];
          final families = <String>[];
          var logins = 0;

          List<_P> initial() => [_inactive, _inactive];
          List<_P> fallback() => provider == 'phml'
              ? [_inactive, _active, _active, _dependent, _unrelated]
              : [_inactive, _active, _active, _unrelated];

          Object rows(List<_P> people) {
            switch (provider) {
              case 'hygeia':
                return [
                  for (final p in people)
                    {
                      'memberid': int.parse(p.id),
                      'legacycode': p.id,
                      'dependantid': 0,
                      'firstname': p.first,
                      'othername': p.middle,
                      'lastname': p.last,
                      'isterminated': !p.active,
                    },
                ];
              case 'tht':
                return [
                  for (final p in people)
                    {
                      'LegacyCode': '${p.id}-00',
                      'FirstName': p.first,
                      'OtherName': p.middle,
                      'LastName': p.last,
                      'IsTerminated': p.active ? 'false' : 'true',
                    },
                ];
              case 'phml':
                return {
                  'data': [
                    for (final p in people)
                      {
                        'nhis_no': p.id,
                        'firstname': '${p.first} ${p.middle}'.trim(),
                        'surname': p.last,
                        'dependant_type': 'Principal',
                        'status': p.active ? 'Active' : 'Terminated',
                      },
                  ],
                };
              default:
                final html = people
                    .map(
                      (p) =>
                          '<tr><td>1</td><td></td>'
                          '<td>${p.first} ${p.middle} ${p.last}</td>'
                          '<td>${p.id}</td><td>1991-02-03</td>'
                          '<td>Acme Ltd</td><td>Bastion</td><td>Self</td>'
                          '<td>${p.active ? 'Yes' : 'No'}</td><td></td></tr>',
                    )
                    .join();
                if (people.isEmpty) return '<p>No record found</p>';
                return '<input name="search_text"><table>$html</table>';
            }
          }

          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          server.listen((req) async {
            final path = req.uri.path;
            final q = req.uri.queryParameters;
            final text = await utf8.decoder.bind(req).join();
            final res = req.response;
            Object? body;

            if (provider == 'hygeia') {
              if (path.endsWith('/providerlogin')) {
                logins++;
                body = {
                  'success': true,
                  'token': jsonEncode({'access_token': 'fake'}),
                  'provider': {'providerId': 1},
                };
              } else if (path.endsWith('/member/searchwithname')) {
                final term =
                    (jsonDecode(text) as Map)['SearchTarget'] as String;
                searches.add(term);
                body = rows(
                  term == 'Mirellow Lena'
                      ? initial()
                      : term == 'Mirellow'
                      ? fallback()
                      : [],
                );
              } else if (path.endsWith('/member/searchwithenrolleenumber')) {
                families.add(
                  (jsonDecode(text) as Map)['SearchTarget'] as String,
                );
                body = [];
              }
            } else if (provider == 'tht') {
              if (path == '/portal/' || path == '/portal') {
                body = '<html>login</html>';
              } else if (path.endsWith('/Main/Login')) {
                logins++;
                body = '<html>dashboard</html>';
              } else if (path.endsWith('/SearchMembers')) {
                final option = q['option'];
                final value = q['value'] ?? '';
                if (option == 'IID') {
                  families.add(value);
                  body = [];
                } else {
                  searches.add('$option:$value');
                  body = rows(
                    option == 'lastname' && value == 'MIRELLOW'
                        ? initial()
                        : option == 'firstname' && value == 'MIRELLOW'
                        ? fallback()
                        : [],
                  );
                }
              } else if (path.endsWith('/GetEligibilityIID')) {
                body = [];
              }
            } else if (provider == 'bastion') {
              if (path == '/admin/') {
                body = '<html>admin</html>';
              } else if (path == '/login.php') {
                logins++;
                body = {'msg': 'not_change'};
              } else if (path.endsWith('get_member_for_authorization.html')) {
                if (req.method == 'GET') {
                  body = '<input name="search_text">';
                } else {
                  final term = Uri.splitQueryString(text)['search_text'] ?? '';
                  searches.add(term);
                  body = rows(
                    term == 'Mirellow Lena'
                        ? initial()
                        : term == 'Mirellow'
                        ? fallback()
                        : [],
                  );
                }
              }
            } else if (provider == 'phml') {
              if (path == '/hospital/auth') {
                body = '<input name="_token" value="tok">';
              } else if (path == '/hospital/login') {
                logins++;
                body = {'status': true, 'message': 'ok'};
              } else if (path == '/hospital/dashboard/enrollees/datatables') {
                final term = q['search[value]'] ?? '';
                searches.add(term);
                body = rows(
                  term == 'Lena Mirellow'
                      ? initial()
                      : term == 'Mirellow'
                      ? fallback()
                      : [],
                );
              } else if (path ==
                  '/hospital/dashboard/request/search/enrollee') {
                families.add(q['enrollee_nhis_no'] ?? '');
                body = {'data': []};
              }
            }

            if (body == null) {
              res.statusCode = 404;
            } else if (body is String) {
              res.headers.contentType = ContentType.html;
              res.write(body);
            } else {
              res.headers.contentType = ContentType.json;
              res.write(jsonEncode(body));
            }
            await res.close();
          });

          addTearDown(() => server.close(force: true));
          final url = 'http://127.0.0.1:${server.port}';
          final HmoClient client = switch (provider) {
            'hygeia' => HygeiaClient(base: url),
            'tht' => ThtClient(base: '$url/portal'),
            'bastion' => BastionClient(base: url),
            _ => PhmlClient(base: url),
          };
          final session = await client.login(const HmoCredentials('u', 'p'));
          final result = await client.search(session, 'Lena Mirellow');

          final expectedFallback = provider == 'tht'
              ? 'firstname:MIRELLOW'
              : 'Mirellow';
          expect(searches, contains(expectedFallback));
          final records = result.records;
          expect(records.first.name, 'Lena Mirellow Bamidele');
          expect(records.first.status, isNot('not eligible'));
          expect(records.last.name, 'Lena Mirellow Adewale');
          expect(records.last.status, 'not eligible');
          expect(
            records.map((m) => m.name),
            isNot(contains('Zainab Mirellow')),
          );
          expect(records, hasLength(provider == 'phml' ? 3 : 2));
          if (provider == 'bastion') {
            expect(logins, 1);
          } else {
            expect(families, isNotEmpty);
            expect(families, contains(startsWith('8000002')));
          }
        },
      );
    }
  });
}
