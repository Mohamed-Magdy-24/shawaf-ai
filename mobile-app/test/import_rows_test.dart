import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/employees/domain/import_rows.dart';

void main() {
  test('rows without a department go to the department being viewed', () {
    final p = parseImportRows('E1, Ali\nE2, Sara, Safety', defaultDepartment: 'IT');
    expect(p.perDepartment, {'IT': 1, 'Safety': 1});
    expect(p.rows.first.department, 'IT');
  });
  test('an Excel paste (tabs, header) is split across departments and new ones are listed', () {
    final p = parseImportRows('Employee ID\tFull Name\tDepartment\nE1\tAli\tIT\nE2\tSara\tSafety\nE3\tOmar\tit\n');
    expect(p.perDepartment, {'IT': 2, 'Safety': 1});
    expect(p.newDepartments(['IT']), ['Safety']);
    expect(parseImportRows('E1,A,it', known: ['IT']).rows.single.department, 'IT');
  });
  test('bad lines are counted, quotes survive, and nothing is invented', () {
    final p = parseImportRows('E1,"Doe, Jo",Ops\nonlyone\n,NoId,Ops');
    expect(p.skipped, 2);
    expect(p.toCsv(), 'E1,"Doe, Jo",Ops');
    expect(parseImportRows('E9,Zed').rows.single.department, 'Not set');
  });
}
