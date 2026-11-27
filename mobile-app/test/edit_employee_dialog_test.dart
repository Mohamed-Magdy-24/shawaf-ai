import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/employees/presentation/widgets/edit_employee_dialog.dart';

void main() {
  Future<EmployeeEdit?> open(
      WidgetTester t, void Function(Future<EmployeeEdit?>) grab) async {
    late BuildContext ctx;
    await t.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      ctx = c;
      return const SizedBox();
    })));
    final f = showDialog<EmployeeEdit>(
        context: ctx,
        builder: (_) => const EditEmployeeDialog(
            employeeId: 'E1', fullName: 'Old Name', department: 'QA'));
    grab(f);
    await t.pumpAndSettle();
    return null;
  }

  testWidgets('prefilled values are returned trimmed on save', (t) async {
    late Future<EmployeeEdit?> f;
    await open(t, (x) => f = x);
    expect(find.text('Old Name'), findsOneWidget);
    await t.enterText(find.byKey(const Key('edit-name')), '  New Name ');
    await t.enterText(find.byKey(const Key('edit-department')), 'Ops');
    await t.tap(find.byKey(const Key('save-employee')));
    await t.pumpAndSettle();
    final r = await f;
    expect(r!.fullName, 'New Name');
    expect(r.department, 'Ops');
  });

  testWidgets('empty name is refused and the dialog stays open', (t) async {
    late Future<EmployeeEdit?> f;
    await open(t, (x) => f = x);
    await t.enterText(find.byKey(const Key('edit-name')), '   ');
    await t.tap(find.byKey(const Key('save-employee')));
    await t.pump();
    expect(find.text('Enter a name'), findsOneWidget);
    expect(find.byKey(const Key('save-employee')), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(await f, isNull);
  });
}
