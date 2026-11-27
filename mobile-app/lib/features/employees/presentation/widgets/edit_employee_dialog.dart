import 'package:material_ui/material_ui.dart';
import '../../../../core/theme/app_theme.dart';

/// Result of the edit dialog.
class EmployeeEdit {
  final String fullName;
  final String department;
  const EmployeeEdit(this.fullName, this.department);
}

/// Form for an employee's name and department. The employee ID is shown but cannot change, because
/// violations and photos are keyed to it.
class EditEmployeeDialog extends StatefulWidget {
  final String employeeId;
  final String fullName;
  final String department;
  const EditEmployeeDialog(
      {super.key,
      required this.employeeId,
      required this.fullName,
      required this.department});
  @override
  State<EditEmployeeDialog> createState() => _EditEmployeeDialogState();
}

class _EditEmployeeDialogState extends State<EditEmployeeDialog> {
  late final _name = TextEditingController(text: widget.fullName);
  late final _dept = TextEditingController(text: widget.department);
  final _form = GlobalKey<FormState>();

  @override
  void dispose() {
    _name.dispose();
    _dept.dispose();
    super.dispose();
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    Navigator.pop(context, EmployeeEdit(_name.text.trim(), _dept.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppColors.panel,
      shape: const RoundedRectangleBorder(borderRadius: AppRadius.cardAll),
      title: Text('Edit employee', style: AppTypography.titleLarge),
      content: SizedBox(
        width: 380,
        child: Form(
          key: _form,
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Employee ID ${widget.employeeId} cannot be changed.',
                    style: AppTypography.bodySmall
                        .copyWith(color: AppColors.textMuted)),
                const SizedBox(height: 14),
                TextFormField(
                  key: const Key('edit-name'),
                  controller: _name,
                  autofocus: true,
                  maxLength: 128,
                  decoration: const InputDecoration(labelText: 'Full name'),
                  validator: (v) =>
                      (v ?? '').trim().isEmpty ? 'Enter a name' : null,
                  onFieldSubmitted: (_) => _save(),
                ),
                TextFormField(
                  key: const Key('edit-department'),
                  controller: _dept,
                  maxLength: 128,
                  decoration: const InputDecoration(labelText: 'Department'),
                  onFieldSubmitted: (_) => _save(),
                ),
              ]),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        FilledButton(
            key: const Key('save-employee'),
            onPressed: _save,
            child: const Text('Save')),
      ],
    );
  }
}
