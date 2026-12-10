import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:equatable/equatable.dart';
import '../../../../core/errors/error_message.dart';
import '../../../../models/models.dart';
import '../../domain/repositories/employee_repository.dart';

abstract class EmployeeState extends Equatable {
  const EmployeeState();
  @override
  List<Object?> get props => [];
}

class EmployeeInitial extends EmployeeState {
  const EmployeeInitial();
}

class EmployeeLoading extends EmployeeState {
  const EmployeeLoading();
}

class EmployeeLoaded extends EmployeeState {
  final List<Employee> employees;
  final List<EmployeePresence> presence;

  const EmployeeLoaded({
    required this.employees,
    required this.presence,
  });

  @override
  List<Object?> get props => [employees, presence];
}

class EmployeeError extends EmployeeState {
  final String message;
  const EmployeeError(this.message);

  @override
  List<Object?> get props => [message];
}

class EmployeeCubit extends Cubit<EmployeeState> {
  final IEmployeeRepository _repository;

  EmployeeCubit({required IEmployeeRepository repository})
      : _repository = repository,
        super(const EmployeeInitial());

  Future<void> load(String siteId) async {
    emit(const EmployeeLoading());
    try {
      final employees = await _repository.getEmployees(siteId);
      final presence = await _repository.getEmployeePresence(siteId);
      emit(EmployeeLoaded(employees: employees, presence: presence));
    } catch (e) {
      emit(EmployeeError(errorMessage(e)));
    }
  }

  /// Enrolls one employee, then reloads the list. No error state is
  /// emitted here on purpose: a duplicate id is a form problem, not a
  /// page failure — the enroll form catches what this throws (including
  /// the 409 ServerException) and shows its own message, and flipping
  /// the page to its error state would throw away the loaded list over
  /// a form error. load() above carries the error state for the reload.
  Future<Employee> enrollEmployee(
      String siteId, Map<String, dynamic> payload) async {
    final emp = await _repository.registerEmployee(siteId, payload);
    await load(siteId);
    return emp;
  }

  /// Imports employees in bulk, then reloads the list. Same contract as
  /// [enrollEmployee]: both import callers catch and show their own
  /// message, so no error state is emitted from here.
  Future<int> bulkImport(String siteId, String csvOrJson) async {
    final count = await _repository.importEmployees(siteId, csvOrJson);
    await load(siteId);
    return count;
  }
}
