import 'package:amigos/l10n/l10n.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../config/app_colors.dart';
import '../../services/username_service.dart';

/// Username input that checks, as you type, whether the name is still free.
class UsernameField extends StatefulWidget {
  final TextEditingController controller;
  final String uid;

  /// Set from outside when saving found the name was taken after all.
  final String? forcedError;

  const UsernameField({
    super.key,
    required this.controller,
    required this.uid,
    this.forcedError,
  });

  @override
  State<UsernameField> createState() => _UsernameFieldState();
}

class _UsernameFieldState extends State<UsernameField> {
  Timer? _debounce;
  bool _checking = false;
  bool? _available;
  String _checked = '';

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChanged);
    _onChanged();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    widget.controller.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    final value = widget.controller.text.trim();
    _debounce?.cancel();
    if (UsernameService.validate(value) != null) {
      if (_available != null || _checking) {
        setState(() {
          _available = null;
          _checking = false;
        });
      }
      return;
    }
    if (value == _checked) return;
    setState(() {
      _checking = true;
      _available = null;
    });
    _debounce = Timer(const Duration(milliseconds: 450), () async {
      bool? free;
      try {
        free = await UsernameService.isAvailable(value, widget.uid);
      } catch (_) {
        free = null; // offline: decided when saving
      }
      if (!mounted || widget.controller.text.trim() != value) return;
      setState(() {
        _checked = value;
        _checking = false;
        _available = free;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    Widget? suffix;
    String? helper;
    Color helperColor = AppColors.textSecondary;
    if (_checking) {
      suffix = const Padding(
        padding: EdgeInsets.all(14),
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    } else if (_available == true) {
      suffix = const Icon(Icons.check_circle_rounded, color: AppColors.success);
      helper = 'Available'.tr;
      helperColor = AppColors.success;
    } else if (_available == false) {
      suffix = const Icon(Icons.cancel_rounded, color: AppColors.error);
      helper = 'Already taken. Try another one'.tr;
      helperColor = AppColors.error;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Username'.tr,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 8),
        TextFormField(
          controller: widget.controller,
          autocorrect: false,
          enableSuggestions: false,
          textInputAction: TextInputAction.done,
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[a-zA-Z0-9._]')),
            LengthLimitingTextInputFormatter(20),
          ],
          validator: (value) {
            final problem = UsernameService.validate(value);
            if (problem != null) return problem;
            if (_available == false) return 'Already taken. Try another one'.tr;
            return null;
          },
          decoration: InputDecoration(
            hintText: 'e.g. rupesh_18'.tr,
            prefixIcon: const Icon(Icons.alternate_email_rounded),
            suffixIcon: suffix,
            errorText: widget.forcedError,
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 6, left: 4),
          child: Text(
            helper ??
                'Unique to you. 3–20 letters, numbers, dots or underscores. '
                    'Friends search for you by this.',
            style: TextStyle(fontSize: 12.5, color: helperColor),
          ),
        ),
      ],
    );
  }
}
