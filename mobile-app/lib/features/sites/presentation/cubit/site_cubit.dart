import 'package:flutter_bloc/flutter_bloc.dart';
import '../../domain/repositories/site_repository.dart';
import 'site_state.dart';

export 'site_state.dart';

class SiteCubit extends Cubit<SiteState> {
  final ISiteRepository _repository;

  SiteCubit({required ISiteRepository repository})
      : _repository = repository,
        super(const SiteInitial());

  Future<void> loadSites({String? preferredSiteCode}) async {
    emit(const SiteLoading());
    try {
      final sites = await _repository.getSites();
      if (sites.isEmpty) {
        emit(const SiteEmptyError());
        return;
      }

      var selected = sites.first;
      if (preferredSiteCode != null) {
        selected = sites.firstWhere(
          (s) => s.code.toUpperCase() == preferredSiteCode.toUpperCase(),
          orElse: () => sites.first,
        );
      }

      emit(SiteLoaded(sites: sites, selectedSite: selected));
    } catch (e) {
      final msg = e.toString().replaceAll('Exception: ', '');
      emit(SiteError(msg));
    }
  }

  /// Creates a site from the admin's input, then reloads and selects it.
  /// Returns null on success, or the message to show on the form.
  Future<String?> createSite({
    required String name,
    required String code,
    required String timezone,
    String? location,
  }) async {
    try {
      final created = await _repository.createSite(
        name: name,
        code: code,
        timezone: timezone,
        location: location,
      );
      await loadSites(preferredSiteCode: created.code);
      return null;
    } catch (e) {
      return e.toString().replaceAll('Exception: ', '');
    }
  }

  void selectSite(String siteId) {
    if (state is SiteLoaded) {
      final current = state as SiteLoaded;
      final target = current.sites.firstWhere(
        (s) => s.id == siteId || s.code.toUpperCase() == siteId.toUpperCase(),
        orElse: () => current.selectedSite,
      );
      if (target != current.selectedSite) {
        emit(SiteLoaded(sites: current.sites, selectedSite: target));
      }
    }
  }

  void switchSiteByCode(String code) {
    selectSite(code);
  }
}
