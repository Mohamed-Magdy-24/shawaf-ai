/// One employee row read from pasted spreadsheet text.
class ImportRow {
  final String employeeId, fullName, department;
  const ImportRow(this.employeeId, this.fullName, this.department);
}

/// The result of reading pasted rows: valid rows, how many lines were skipped, and the departments used.
class ImportPlan {
  final List<ImportRow> rows;
  final int skipped;
  const ImportPlan(this.rows, this.skipped);

  /// Rows per department, in the order the departments first appear.
  Map<String, int> get perDepartment {
    final m = <String, int>{};
    for (final r in rows) {
      m[r.department] = (m[r.department] ?? 0) + 1;
    }
    return m;
  }

  /// Departments in the sheet that do not exist yet ([known], compared without case).
  List<String> newDepartments(Iterable<String> known) {
    final have = {for (final k in known) k.trim().toLowerCase()};
    return [for (final d in perDepartment.keys) if (!have.contains(d.toLowerCase())) d];
  }

  /// Clean comma-separated text the server imports: id, name, department (always filled).
  String toCsv() => rows.map((r) => [r.employeeId, r.fullName, r.department].map(_cell).join(',')).join('\n');

  static String _cell(String v) => v.contains(RegExp('[,"\n]')) ? '"${v.replaceAll('"', '""')}"' : v;
}

List<String> _split(String line) {
  final sep = line.contains('\t') ? '\t' : (line.contains(';') && !line.contains(',') ? ';' : ',');
  final out = <String>[];
  final b = StringBuffer();
  var quoted = false;
  for (var i = 0; i < line.length; i++) {
    final c = line[i];
    if (c == '"') {
      if (quoted && i + 1 < line.length && line[i + 1] == '"') {
        b.write('"');
        i++;
      } else {
        quoted = !quoted;
      }
    } else if (c == sep && !quoted) {
      out.add(b.toString().trim());
      b.clear();
    } else {
      b.write(c);
    }
  }
  out.add(b.toString().trim());
  return out;
}

/// Reads rows pasted from a spreadsheet or CSV (employee_id, full_name, department; a header row is optional).
/// A row without a department goes to [defaultDepartment] (the department being viewed), or "Not set".
ImportPlan parseImportRows(String text, {String? defaultDepartment, String notSet = 'Not set', Iterable<String> known = const []}) {
  // One spelling per department: an existing department wins, then the first spelling in the sheet.
  final canon = <String, String>{for (final k in known) if (k.trim().isNotEmpty) k.trim().toLowerCase(): k.trim()};
  String canonical(String d) => canon.putIfAbsent(d.toLowerCase(), () => d);
  final fallback = (defaultDepartment ?? '').trim().isEmpty ? notSet : defaultDepartment!.trim();
  final rows = <ImportRow>[];
  var skipped = 0;
  final lines = text.split(RegExp(r'\r?\n')).where((l) => l.trim().isNotEmpty).toList();
  var idCol = 0, nameCol = 1, deptCol = 2;
  for (var i = 0; i < lines.length; i++) {
    final cols = _split(lines[i]);
    if (i == 0) {
      final low = cols.map((c) => c.toLowerCase().replaceAll(' ', '_')).toList();
      if (low.any((c) => c == 'employee_id' || c == 'id' || c == 'full_name' || c == 'name' || c == 'department')) {
        final id = low.indexWhere((c) => c == 'employee_id' || c == 'id');
        final nm = low.indexWhere((c) => c == 'full_name' || c == 'name');
        final dp = low.indexWhere((c) => c == 'department' || c == 'dept');
        if (id >= 0) idCol = id;
        if (nm >= 0) nameCol = nm;
        deptCol = dp; // -1 when the sheet has no department column
        continue;
      }
    }
    String at(int c) => c >= 0 && c < cols.length ? cols[c] : '';
    final id = at(idCol), name = at(nameCol), dept = at(deptCol);
    if (id.isEmpty || name.isEmpty) {
      skipped++;
      continue;
    }
    rows.add(ImportRow(id, name, canonical(dept.isEmpty ? fallback : dept)));
  }
  return ImportPlan(rows, skipped);
}
