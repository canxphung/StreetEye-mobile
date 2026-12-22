import 'package:material_ui/material_ui.dart';
import '../../services/maps/map_models.dart';
import '../../services/maps/map_service.dart';
import '../../services/maps/sample_map_service.dart';
import '../../ui/theme/app_colors.dart';
import '../../ui/theme/app_spacing.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/widgets/app_banner.dart';
import '../../ui/widgets/app_button.dart';
import '../../ui/widgets/app_chip.dart';
import '../../ui/widgets/app_icon.dart';
import '../../ui/widgets/app_pill.dart';
import '../../ui/widgets/app_text_field.dart';
import '../../ui/widgets/app_top_bar.dart';

/// C1: Vietnamese destination search. Returns a resolved [PlaceLocation] via `Navigator.pop`.
class DestinationSearchScreen extends StatefulWidget {
  const DestinationSearchScreen({super.key, required this.mapService});

  final MapService mapService;

  @override
  State<DestinationSearchScreen> createState() => _DestinationSearchScreenState();
}

class _DestinationSearchScreenState extends State<DestinationSearchScreen> {
  final _controller = TextEditingController();
  bool _loading = false;
  String? _inputError;
  Object? _searchError;
  bool _hasSearched = false;
  List<PlaceSuggestion> _results = const [];
  String? _resolvingId;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _search([String? presetQuery]) async {
    final query = (presetQuery ?? _controller.text).trim();
    if (presetQuery != null) {
      _controller.text = presetQuery;
    }
    if (query.isEmpty) {
      setState(() {
        _inputError = 'Nhập tên địa điểm hoặc khu vực trước khi tìm.';
        _searchError = null;
        _hasSearched = false;
        _results = const [];
      });
      return;
    }
    setState(() {
      _loading = true;
      _inputError = null;
      _searchError = null;
      _hasSearched = true;
    });
    try {
      final list = await widget.mapService.searchPlaces(query);
      if (!mounted) return;
      setState(() {
        _results = list;
        _loading = false;
      });
    } on Exception catch (e) {
      if (!mounted) return;
      setState(() {
        _searchError = e;
        _loading = false;
        _results = const [];
      });
    }
  }

  Future<void> _selectSuggestion(PlaceSuggestion item) async {
    setState(() {
      _resolvingId = item.refId;
      _searchError = null;
    });
    try {
      final place = await widget.mapService.getPlace(item.refId);
      if (!mounted) return;
      Navigator.pop(context, place);
    } on Exception catch (e) {
      if (!mounted) return;
      setState(() {
        _searchError = e;
        _resolvingId = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isSample = widget.mapService.source == MapRouteSource.sample;

    return Scaffold(
      backgroundColor: AppColors.bgSurface,
      appBar: AppTopBar(
        title: 'Chọn điểm đến',
        onBack: () => Navigator.pop(context),
      ),
      body: Padding(
        padding: const EdgeInsets.all(AppSpace.s16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                AppPill(
                  label: widget.mapService.source.labelVi,
                  icon: isSample ? AppIcons.map : AppIcons.navigation,
                  color: isSample ? AppColors.statusPending : AppColors.brandPrimary,
                  background: isSample ? AppColors.statusPendingSoft : AppColors.brandPrimarySoft,
                ),
              ],
            ),
            const SizedBox(height: AppSpace.s12),
            AppTextField(
              label: 'Bạn muốn đi đâu?',
              controller: _controller,
              hint: 'Ví dụ: ĐHQG, Quận 10, Bến Thành...',
              error: _inputError,
              autofocus: true,
              onSubmitted: (_) => _search(),
            ),
            const SizedBox(height: AppSpace.s12),
            SizedBox(
              width: double.infinity,
              child: AppButton(
                label: 'Tìm kiếm',
                icon: AppIcons.search,
                loading: _loading,
                onPressed: _search,
              ),
            ),
            if (isSample) ...[
              const SizedBox(height: AppSpace.s12),
              Text('Điểm mẫu để kiểm thử (demo.json):', style: AppText.caption.copyWith(color: AppColors.textSecondary)),
              const SizedBox(height: AppSpace.s4),
              Wrap(
                spacing: AppSpace.s8,
                children: [
                  AppChip(
                    label: 'ĐHQG',
                    selected: false,
                    onTap: () => _selectSuggestion(
                      PlaceSuggestion(
                        refId: SampleMapService.dhqgDestination.refId,
                        name: SampleMapService.dhqgDestination.name,
                        address: SampleMapService.dhqgDestination.address,
                        source: MapRouteSource.sample,
                      ),
                    ),
                  ),
                  AppChip(
                    label: 'Quận 10',
                    selected: false,
                    onTap: () => _selectSuggestion(
                      PlaceSuggestion(
                        refId: SampleMapService.q10Destination.refId,
                        name: SampleMapService.q10Destination.name,
                        address: SampleMapService.q10Destination.address,
                        source: MapRouteSource.sample,
                      ),
                    ),
                  ),
                  AppChip(
                    label: 'Ngoài vùng (K03)',
                    selected: false,
                    onTap: () => _selectSuggestion(
                      PlaceSuggestion(
                        refId: SampleMapService.outsidePilotDestination.refId,
                        name: SampleMapService.outsidePilotDestination.name,
                        address: SampleMapService.outsidePilotDestination.address,
                        source: MapRouteSource.sample,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: AppSpace.s16),
            if (_searchError != null) ...[
              AppBanner(
                type: AppBannerType.error,
                message: 'Không tìm được địa điểm: $_searchError',
                action: 'Thử lại',
                onAction: _search,
              ),
              const SizedBox(height: AppSpace.s12),
            ],
            Expanded(child: _buildResults()),
          ],
        ),
      ),
    );
  }

  Widget _buildResults() {
    if (_loading) {
      return const Center(child: AppSpinner(size: 28, color: AppColors.brandPrimary));
    }
    if (_hasSearched && _results.isEmpty && _searchError == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.s24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const AppIcon(AppIcons.search, size: 32, color: AppColors.textMuted),
              const SizedBox(height: AppSpace.s12),
              Text(
                'Không tìm thấy kết quả phù hợp.',
                style: AppText.titleM.copyWith(color: AppColors.textPrimary),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: AppSpace.s4),
              Text(
                'Hãy thử từ khóa khác hoặc chọn một tuyến mẫu ở trên.',
                style: AppText.bodySmall.copyWith(color: AppColors.textSecondary),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }
    return ListView.separated(
      itemCount: _results.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final item = _results[index];
        final busy = _resolvingId == item.refId;
        return ListTile(
          contentPadding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
          leading: const AppIcon(AppIcons.locate, color: AppColors.brandPrimary),
          title: Text(item.name, style: AppText.bodyStrong.copyWith(color: AppColors.textPrimary)),
          subtitle: Text(item.address, style: AppText.bodySmall.copyWith(color: AppColors.textSecondary)),
          trailing: busy
              ? const AppSpinner(size: 20, color: AppColors.brandPrimary)
              : const AppIcon(AppIcons.chevronRight, size: 20, color: AppColors.textSecondary),
          onTap: busy ? null : () => _selectSuggestion(item),
        );
      },
    );
  }
}
