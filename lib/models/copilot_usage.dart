/// Modelos de uso por turno/sesión y cuota mensual de cuenta de GitHub Copilot.
class CopilotTurnUsage {
  final int inputTokens;
  final int outputTokens;
  final int cachedInputTokens;
  final double? premiumRequests;

  const CopilotTurnUsage({
    this.inputTokens = 0,
    this.outputTokens = 0,
    this.cachedInputTokens = 0,
    this.premiumRequests,
  });

  static const CopilotTurnUsage empty = CopilotTurnUsage();

  int get totalTokens => inputTokens + outputTokens;

  bool get hasTokens =>
      inputTokens > 0 || outputTokens > 0 || cachedInputTokens > 0;

  bool get hasData =>
      hasTokens || (premiumRequests != null && premiumRequests! > 0);

  CopilotTurnUsage operator +(CopilotTurnUsage other) {
    final double? combinedPremium;
    if (premiumRequests == null && other.premiumRequests == null) {
      combinedPremium = null;
    } else {
      combinedPremium = (premiumRequests ?? 0) + (other.premiumRequests ?? 0);
    }
    return CopilotTurnUsage(
      inputTokens: inputTokens + other.inputTokens,
      outputTokens: outputTokens + other.outputTokens,
      cachedInputTokens: cachedInputTokens + other.cachedInputTokens,
      premiumRequests: combinedPremium,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'inputTokens': inputTokens,
    'outputTokens': outputTokens,
    'cachedInputTokens': cachedInputTokens,
    if (premiumRequests != null) 'premiumRequests': premiumRequests,
  };

  factory CopilotTurnUsage.fromJson(Map<String, dynamic> json) {
    return CopilotTurnUsage(
      inputTokens: _readInt(json, const <String>[
        'inputTokens',
        'input_tokens',
        'promptTokens',
        'prompt_tokens',
      ]),
      outputTokens: _readInt(json, const <String>[
        'outputTokens',
        'output_tokens',
        'completionTokens',
        'completion_tokens',
      ]),
      cachedInputTokens: _readInt(json, const <String>[
        'cachedInputTokens',
        'cached_input_tokens',
        'cacheReadTokens',
        'cache_read_tokens',
        'cacheReadInputTokens',
        'cache_read_input_tokens',
      ]),
      premiumRequests: _readDouble(json, const <String>[
        'premiumRequests',
        'premium_requests',
        'premiumInteractions',
        'premium_interactions',
      ]),
    );
  }

  /// Formatea un número de tokens en formato compacto (ej. `950`, `4.2k`, `1.1M`).
  static String formatTokens(int count) {
    if (count < 1000) return '$count';
    if (count < 1000000) {
      final k = count / 1000.0;
      return k >= 100 ? '${k.round()}k' : '${k.toStringAsFixed(1)}k';
    }
    final m = count / 1000000.0;
    return '${m.toStringAsFixed(2)}M';
  }
}

/// Motivo por el cual no se pudo consultar la cuota de la cuenta en GitHub.
enum CopilotQuotaUnavailableReason {
  ghNotInstalled,
  ghNotAuthenticated,
  apiError,
}

/// Snapshot de cuota mensual de una cuenta de GitHub Copilot
/// (obtenido desde `gh api /copilot_internal/user`).
class CopilotAccountQuota {
  final String? planName;
  final DateTime? resetDate;
  final int? premiumEntitlement;
  final int? premiumRemaining;
  final double? premiumPercentRemaining;
  final bool premiumUnlimited;
  final int? chatEntitlement;
  final int? chatRemaining;
  final bool chatUnlimited;
  final DateTime fetchedAt;
  final CopilotQuotaUnavailableReason? unavailableReason;
  final String? errorMessage;

  const CopilotAccountQuota({
    this.planName,
    this.resetDate,
    this.premiumEntitlement,
    this.premiumRemaining,
    this.premiumPercentRemaining,
    this.premiumUnlimited = false,
    this.chatEntitlement,
    this.chatRemaining,
    this.chatUnlimited = false,
    required this.fetchedAt,
    this.unavailableReason,
    this.errorMessage,
  });

  bool get isAvailable => unavailableReason == null;

  bool get hasPremiumQuota =>
      isAvailable &&
      (premiumUnlimited ||
          (premiumEntitlement != null && premiumEntitlement! > 0) ||
          premiumPercentRemaining != null);

  int? get premiumUsed {
    if (premiumEntitlement == null || premiumRemaining == null) return null;
    final used = premiumEntitlement! - premiumRemaining!;
    return used < 0 ? 0 : used;
  }

  /// Porcentaje restante normalizado entre 0 y 100.
  double? get effectivePercentRemaining {
    if (premiumUnlimited) return 100;
    if (premiumPercentRemaining != null) {
      return premiumPercentRemaining!.clamp(0.0, 100.0);
    }
    if (premiumEntitlement != null &&
        premiumEntitlement! > 0 &&
        premiumRemaining != null) {
      return ((premiumRemaining! / premiumEntitlement!) * 100.0).clamp(
        0.0,
        100.0,
      );
    }
    return null;
  }

  /// Parseo tolerante del JSON devuelto por `GET /copilot_internal/user`.
  factory CopilotAccountQuota.fromCopilotInternalUserJson(
    Map<String, dynamic> json, {
    DateTime? fetchedAt,
  }) {
    final now = fetchedAt ?? DateTime.now();
    final planName = _readString(json, const <String>[
      'copilot_plan',
      'plan',
      'sku',
      'access_type_sku',
    ]);

    final resetDateRaw = _readString(json, const <String>[
      'quota_reset_date_utc',
      'quota_reset_date',
      'limited_user_reset_date',
    ]);
    final resetDate = resetDateRaw != null
        ? DateTime.tryParse(resetDateRaw)
        : null;

    Map<String, dynamic>? premiumSnap;
    Map<String, dynamic>? chatSnap;

    final rawSnapshots = json['quota_snapshots'];
    if (rawSnapshots is Map) {
      final snapshots = Map<String, dynamic>.from(rawSnapshots);
      final rawPremium =
          snapshots['premium_interactions'] ??
          snapshots['premium_requests'] ??
          snapshots['premium'];
      if (rawPremium is Map) {
        premiumSnap = Map<String, dynamic>.from(rawPremium);
      }
      final rawChat = snapshots['chat'];
      if (rawChat is Map) {
        chatSnap = Map<String, dynamic>.from(rawChat);
      }
    }

    int? premiumEntitlement;
    int? premiumRemaining;
    double? premiumPercent;
    bool premiumUnlimited = false;

    if (premiumSnap != null) {
      premiumUnlimited = premiumSnap['unlimited'] == true;
      premiumEntitlement = _readNullableInt(premiumSnap, const <String>[
        'entitlement',
        'limit',
        'total',
      ]);
      premiumRemaining = _readNullableInt(premiumSnap, const <String>[
        'remaining',
        'quota_remaining',
      ]);
      premiumPercent = _readDouble(premiumSnap, const <String>[
        'percent_remaining',
        'percentRemaining',
      ]);
    } else {
      // Fallback para cuentas con campos planos (ej. limited_user_quotas).
      final limitedQuotas = json['limited_user_quotas'];
      final monthlyQuotas = json['monthly_quotas'];
      if (limitedQuotas is Map && monthlyQuotas is Map) {
        final lq = Map<String, dynamic>.from(limitedQuotas);
        final mq = Map<String, dynamic>.from(monthlyQuotas);
        premiumRemaining = _readNullableInt(lq, const <String>[
          'premium_interactions',
          'chat',
        ]);
        premiumEntitlement = _readNullableInt(mq, const <String>[
          'premium_interactions',
          'chat',
        ]);
      }
    }

    int? chatEntitlement;
    int? chatRemaining;
    bool chatUnlimited = false;

    if (chatSnap != null) {
      chatUnlimited = chatSnap['unlimited'] == true;
      chatEntitlement = _readNullableInt(chatSnap, const <String>[
        'entitlement',
        'limit',
        'total',
      ]);
      chatRemaining = _readNullableInt(chatSnap, const <String>[
        'remaining',
        'quota_remaining',
      ]);
    }

    return CopilotAccountQuota(
      planName: planName,
      resetDate: resetDate,
      premiumEntitlement: premiumEntitlement,
      premiumRemaining: premiumRemaining,
      premiumPercentRemaining: premiumPercent,
      premiumUnlimited: premiumUnlimited,
      chatEntitlement: chatEntitlement,
      chatRemaining: chatRemaining,
      chatUnlimited: chatUnlimited,
      fetchedAt: now,
    );
  }

  factory CopilotAccountQuota.unavailable({
    required CopilotQuotaUnavailableReason reason,
    String? errorMessage,
    DateTime? fetchedAt,
  }) {
    return CopilotAccountQuota(
      fetchedAt: fetchedAt ?? DateTime.now(),
      unavailableReason: reason,
      errorMessage: errorMessage,
    );
  }
}

int _readInt(Map<String, dynamic> map, List<String> keys) {
  return _readNullableInt(map, keys) ?? 0;
}

int? _readNullableInt(Map<String, dynamic> map, List<String> keys) {
  for (final k in keys) {
    final v = map[k];
    if (v is int) return v;
    if (v is num) return v.round();
    if (v is String) {
      final parsed = int.tryParse(v.trim());
      if (parsed != null) return parsed;
    }
  }
  return null;
}

double? _readDouble(Map<String, dynamic> map, List<String> keys) {
  for (final k in keys) {
    final v = map[k];
    if (v is num) return v.toDouble();
    if (v is String) {
      final parsed = double.tryParse(v.trim());
      if (parsed != null) return parsed;
    }
  }
  return null;
}

String? _readString(Map<String, dynamic> map, List<String> keys) {
  for (final k in keys) {
    final v = map[k]?.toString().trim();
    if (v != null && v.isNotEmpty) return v;
  }
  return null;
}
