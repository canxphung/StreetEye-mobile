import 'dart:async';
import 'package:material_ui/material_ui.dart';
import '../../services/auth/api_session.dart';
import '../../services/auth/supabase_session_provider.dart';
import '../../ui/theme/app_colors.dart';
import '../../ui/theme/app_spacing.dart';
import '../../ui/theme/app_text.dart';
import '../../ui/widgets/app_button.dart';
import '../../ui/widgets/app_icon.dart';
import '../../ui/widgets/app_text_field.dart';
import '../../ui/widgets/app_top_bar.dart';

/// Minimal OTP auth contract implemented by [SupabaseSessionProvider] and fakes.
abstract interface class EmailOtpClient {
  Future<OtpFlowMode> sendEmailOtp(String email);
  Future<ApiSession> verifyEmailOtp({
    required String rawEmail,
    required String rawCode,
    required OtpFlowMode mode,
    String? expectedOwnerId,
  });
}

class SupabaseEmailOtpAdapter implements EmailOtpClient {
  const SupabaseEmailOtpAdapter(this._provider);
  final SupabaseSessionProvider _provider;

  @override
  Future<OtpFlowMode> sendEmailOtp(String email) => _provider.sendEmailOtp(email);

  @override
  Future<ApiSession> verifyEmailOtp({
    required String rawEmail,
    required String rawCode,
    required OtpFlowMode mode,
    String? expectedOwnerId,
  }) =>
      _provider.verifyEmailOtp(
        rawEmail: rawEmail,
        rawCode: rawCode,
        mode: mode,
        expectedOwnerId: expectedOwnerId,
      );
}

/// Opens the A4–A10 email OTP sheet/flow and returns the verified [ApiSession]
/// (or null if the rider cancelled).
Future<ApiSession?> showEmailOtpSheet(
  BuildContext context, {
  required EmailOtpClient client,
  int queuedCount = 0,
  String? expectedOwnerId,
  bool isLinkingGuest = false,
  Duration resendCooldown = const Duration(seconds: 60),
}) {
  return showModalBottomSheet<ApiSession>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => EmailOtpSheet(
      client: client,
      queuedCount: queuedCount,
      expectedOwnerId: expectedOwnerId,
      isLinkingGuest: isLinkingGuest,
      resendCooldown: resendCooldown,
    ),
  );
}

/// A4 (`16:1063`) / A5 (`16:1255`) / A7 (`136:4758`) / A8 (`136:5015`) /
/// A9 (`136:5276`) / A10 (`136:5362`): 6-digit email OTP sign-in and guest
/// account linking flow.
class EmailOtpSheet extends StatefulWidget {
  const EmailOtpSheet({
    super.key,
    required this.client,
    this.queuedCount = 0,
    this.expectedOwnerId,
    this.isLinkingGuest = false,
    this.resendCooldown = const Duration(seconds: 60),
  });

  final EmailOtpClient client;
  final int queuedCount;
  final String? expectedOwnerId;
  final bool isLinkingGuest;
  final Duration resendCooldown;

  @override
  State<EmailOtpSheet> createState() => _EmailOtpSheetState();
}

class _EmailOtpSheetState extends State<EmailOtpSheet> {
  final _emailController = TextEditingController();
  final _codeController = TextEditingController();

  bool _onCodeStep = false;
  OtpFlowMode _mode = OtpFlowMode.signInEmail;
  bool _sendingEmail = false;
  bool _verifyingCode = false;
  bool _resending = false;
  String? _emailError;
  String? _codeError;
  bool _resendFailed = false;
  int _secondsLeft = 0;
  Timer? _countdownTimer;

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _emailController.dispose();
    _codeController.dispose();
    super.dispose();
  }

  void _startCooldown() {
    _countdownTimer?.cancel();
    _secondsLeft = widget.resendCooldown.inSeconds;
    if (_secondsLeft <= 0) return;
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() {
        if (_secondsLeft <= 1) {
          _secondsLeft = 0;
          timer.cancel();
        } else {
          _secondsLeft--;
        }
      });
    });
  }

  Future<void> _sendCode({bool isResend = false}) async {
    final email = _emailController.text.trim();
    if (email.isEmpty || !email.contains('@')) {
      setState(() => _emailError = 'Nhập đúng địa chỉ email để nhận mã 6 số.');
      return;
    }
    setState(() {
      if (isResend) {
        _resending = true;
        _resendFailed = false;
      } else {
        _sendingEmail = true;
        _emailError = null;
      }
      _codeError = null;
    });

    try {
      final mode = await widget.client.sendEmailOtp(email);
      if (!mounted) return;
      setState(() {
        _mode = mode;
        _onCodeStep = true;
        _sendingEmail = false;
        _resending = false;
        _resendFailed = false;
        _emailError = null;
        _startCooldown();
      });
    } on OtpFlowException catch (e) {
      if (!mounted) return;
      setState(() {
        _sendingEmail = false;
        _resending = false;
        if (isResend) {
          _resendFailed = true;
          _codeError = _resendErrorMessage(e.kind);
        } else {
          _emailError = _sendErrorMessage(e.kind);
        }
      });
    } on Exception {
      if (!mounted) return;
      setState(() {
        _sendingEmail = false;
        _resending = false;
        if (isResend) {
          _resendFailed = true;
          _codeError = 'Không gửi lại được mã. Kiểm tra kết nối rồi thử lại.';
        } else {
          _emailError = 'Không gửi được mã · kiểm tra kết nối rồi thử lại';
        }
      });
    }
  }

  Future<void> _verifyCode() async {
    final code = _codeController.text.trim();
    if (code.length != 6) return;
    setState(() {
      _verifyingCode = true;
      _codeError = null;
      _resendFailed = false;
    });
    try {
      final session = await widget.client.verifyEmailOtp(
        rawEmail: _emailController.text.trim(),
        rawCode: code,
        mode: _mode,
        expectedOwnerId: widget.expectedOwnerId,
      );
      if (!mounted) return;
      Navigator.of(context).pop(session);
    } on OtpFlowException catch (e) {
      if (!mounted) return;
      setState(() {
        _verifyingCode = false;
        _codeError = _verifyErrorMessage(e.kind);
      });
    } on Exception {
      if (!mounted) return;
      setState(() {
        _verifyingCode = false;
        _codeError = 'Không xác nhận được mã. Kiểm tra kết nối rồi thử lại.';
      });
    }
  }

  String _sendErrorMessage(OtpErrorKind kind) => switch (kind) {
        OtpErrorKind.invalidEmail => 'Email chưa đúng định dạng.',
        OtpErrorKind.emailTaken => 'Email này đã gắn với một tài khoản khác.',
        OtpErrorKind.rateLimited => 'Bạn gửi quá nhiều lần. Vui lòng đợi ít phút rồi thử lại.',
        OtpErrorKind.network => 'Không gửi được mã · kiểm tra kết nối rồi thử lại',
        _ => 'Không gửi được mã lúc này. Vui lòng thử lại.',
      };

  String _resendErrorMessage(OtpErrorKind kind) => switch (kind) {
        OtpErrorKind.rateLimited => 'Chưa gửi lại được · vui lòng đợi ít phút.',
        _ => 'Không gửi lại được mã. Kiểm tra kết nối rồi thử lại.',
      };

  String _verifyErrorMessage(OtpErrorKind kind) => switch (kind) {
        OtpErrorKind.invalidCode => 'Mã chưa đúng. Kiểm tra lại email và thử lại.',
        OtpErrorKind.accountMismatch =>
          'Tài khoản này khác với tài khoản đã lưu báo cáo trước đó. Hãy đăng nhập đúng email cũ.',
        OtpErrorKind.rateLimited => 'Thử sai quá nhiều lần. Đợi ít phút rồi gửi lại mã.',
        OtpErrorKind.network => 'Mất kết nối khi xác nhận mã. Kiểm tra mạng rồi thử lại.',
        _ => 'Chưa xác nhận được mã. Vui lòng thử lại.',
      };

  @override
  Widget build(BuildContext context) {
    final viewInsets = MediaQuery.viewInsetsOf(context).bottom;
    final bottomPad = MediaQuery.paddingOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: viewInsets),
      child: Container(
        decoration: const BoxDecoration(
          color: AppColors.bgSurface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl)),
        ),
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            AppSpace.s20,
            AppSpace.s12,
            AppSpace.s20,
            (bottomPad > 12 ? bottomPad : AppSpace.s16) + AppSpace.s8,
          ),
          child: _onCodeStep ? _buildCodeStep() : _buildEmailStep(),
        ),
      ),
    );
  }

  /// A4 / A7 / A8
  Widget _buildEmailStep() {
    final hasError = _emailError != null;
    final title = widget.isLinkingGuest ? 'Liên kết email tài khoản' : 'Đăng nhập để gửi báo cáo';
    final buttonLabel = _sendingEmail
        ? 'Đang gửi mã...'
        : (hasError ? 'Thử lại' : 'Gửi mã');
    final helper = _sendingEmail
        ? 'Đang gửi mã tới email này...'
        : (hasError ? null : 'Mình sẽ gửi mã 6 số vào email này');

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Center(
          child: Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: AppColors.borderDefault,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
        const SizedBox(height: AppSpace.s16),
        Text(title, style: AppText.titleL.copyWith(color: AppColors.textPrimary)),
        const SizedBox(height: AppSpace.s8),
        Text(
          widget.isLinkingGuest
              ? 'Gắn email vào phiên hiện tại giúp giữ nguyên toàn bộ báo cáo và đóng góp cũ.'
              : 'Xem bản đồ không cần tài khoản. Đăng nhập giúp chống spam và theo dõi đóng góp của bạn.',
          style: AppText.bodySmall.copyWith(color: AppColors.textSecondary),
        ),
        const SizedBox(height: AppSpace.s20),
        AppTextField(
          label: 'Email',
          hint: 'ten@email.com',
          controller: _emailController,
          keyboardType: TextInputType.emailAddress,
          helper: helper,
          error: _emailError,
        ),
        const SizedBox(height: AppSpace.s16),
        SizedBox(
          width: double.infinity,
          child: AppButton(
            label: buttonLabel,
            loading: _sendingEmail,
            onPressed: _sendingEmail ? null : () => _sendCode(isResend: false),
          ),
        ),
        if (widget.queuedCount > 0) ...[
          const SizedBox(height: AppSpace.s12),
          Row(
            children: [
              const AppIcon(AppIcons.shieldCheck, size: 18, color: AppColors.statusResolved),
              const SizedBox(width: AppSpace.s8),
              Expanded(
                child: Text(
                  '${widget.queuedCount} báo cáo đã được giữ lại, sẽ gửi ngay sau khi đăng nhập.',
                  style: AppText.caption.copyWith(color: AppColors.textSecondary),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  /// A5 / A9
  Widget _buildCodeStep() {
    final code = _codeController.text;
    final hasError = _codeError != null;
    final mm = (_secondsLeft ~/ 60).toString();
    final ss = (_secondsLeft % 60).toString().padLeft(2, '0');
    final canResend = _secondsLeft == 0 && !_resending;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Semantics(
              button: true,
              label: 'Đổi email',
              child: GestureDetector(
                onTap: _verifyingCode
                    ? null
                    : () => setState(() {
                          _onCodeStep = false;
                          _codeError = null;
                          _resendFailed = false;
                        }),
                behavior: HitTestBehavior.opaque,
                child: const SizedBox(
                  width: 40,
                  height: 40,
                  child: Center(
                    child: AppIcon(AppIcons.chevronLeft, size: 24, color: AppColors.textPrimary),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                'Nhập mã xác nhận',
                style: AppText.titleL.copyWith(color: AppColors.textPrimary),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.s8),
        Text(
          'Đã gửi mã 6 số tới ${_emailController.text.trim()}',
          style: AppText.bodySmall.copyWith(color: AppColors.textSecondary),
        ),
        const SizedBox(height: AppSpace.s20),
        _OtpBoxesField(
          controller: _codeController,
          hasError: hasError && !_resendFailed,
          onChanged: (_) => setState(() {
            if (!_resendFailed) _codeError = null;
          }),
        ),
        if (_codeError != null) ...[
          const SizedBox(height: AppSpace.s12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const AppIcon(AppIcons.alert, size: 18, color: AppColors.statusActive),
              const SizedBox(width: AppSpace.s8),
              Expanded(
                child: Text(
                  _codeError!,
                  style: AppText.caption.copyWith(color: AppColors.statusActive),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: AppSpace.s16),
        SizedBox(
          width: double.infinity,
          child: AppButton(
            label: _verifyingCode ? 'Đang xác nhận...' : 'Xác nhận',
            loading: _verifyingCode,
            onPressed: code.length == 6 && !_verifyingCode ? _verifyCode : null,
          ),
        ),
        const SizedBox(height: AppSpace.s12),
        SizedBox(
          width: double.infinity,
          child: AppButton(
            label: _resendFailed
                ? 'Thử gửi lại mã'
                : (_secondsLeft > 0 ? 'Gửi lại mã sau $mm:$ss' : 'Gửi lại mã'),
            icon: _secondsLeft > 0 && !_resendFailed ? AppIcons.clock : null,
            variant: AppButtonVariant.secondary,
            loading: _resending,
            onPressed: (canResend || _resendFailed) ? () => _sendCode(isResend: true) : null,
          ),
        ),
      ],
    );
  }
}

class _OtpBoxesField extends StatelessWidget {
  const _OtpBoxesField({
    required this.controller,
    required this.hasError,
    required this.onChanged,
  });

  final TextEditingController controller;
  final bool hasError;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final text = controller.text;
    final borderColor = hasError ? AppColors.statusActive : AppColors.borderDefault;
    return Stack(
      alignment: Alignment.center,
      children: [
        Row(
          children: [
            for (var i = 0; i < 6; i++) ...[
              Expanded(
                child: Container(
                  height: 56,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: AppColors.bgSurface,
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    border: Border.all(
                      color: i == text.length && !hasError
                          ? AppColors.brandPrimary
                          : borderColor,
                      width: (i == text.length || hasError) ? 2 : 1.5,
                    ),
                  ),
                  child: Text(
                    i < text.length ? text[i] : '',
                    style: AppText.titleL.copyWith(color: AppColors.textPrimary),
                  ),
                ),
              ),
              if (i < 5) const SizedBox(width: 6),
            ],
          ],
        ),
        Opacity(
          opacity: 0.01,
          child: TextField(
            controller: controller,
            keyboardType: TextInputType.number,
            maxLength: 6,
            autofocus: true,
            onChanged: onChanged,
            decoration: const InputDecoration(
              counterText: '',
              border: InputBorder.none,
            ),
          ),
        ),
      ],
    );
  }
}

/// Optional standalone full-screen wrapper for A5 when pushed directly in tests.
class EmailOtpPage extends StatelessWidget {
  const EmailOtpPage({
    super.key,
    required this.client,
    this.queuedCount = 0,
    this.expectedOwnerId,
  });

  final EmailOtpClient client;
  final int queuedCount;
  final String? expectedOwnerId;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bgSurface,
      appBar: AppTopBar(
        title: 'Đăng nhập',
        onBack: () => Navigator.of(context).pop(),
      ),
      body: SafeArea(
        child: EmailOtpSheet(
          client: client,
          queuedCount: queuedCount,
          expectedOwnerId: expectedOwnerId,
        ),
      ),
    );
  }
}
