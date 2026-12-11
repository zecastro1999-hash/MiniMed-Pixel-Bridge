import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/pump_telemetry.dart';
import '../services/carelink_service.dart';
import '../services/gemini_assistant_service.dart';
import '../services/notification_service.dart';
import '../theme/app_theme.dart';

Future<void> showTargetRangeSheet({
  required BuildContext context,
  required TargetRangeConfig currentRange,
  required Future<void> Function(TargetRangeConfig newRange) onSaved,
}) async {
  int low = currentRange.lowMgDl;
  int high = currentRange.highMgDl;
  final rootPalette = AppPalette.of(context);

  await showModalBottomSheet<void>(
    context: context,
    backgroundColor: rootPalette.cardPrimary,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (ctx) {
      final p = AppPalette.of(ctx);
      final tt = Theme.of(ctx).textTheme;
      return StatefulBuilder(
        builder: (ctx, setModalState) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(22, 22, 22, 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Intervalo-alvo de glicose',
                  style: tt.titleLarge,
                ),
                const SizedBox(height: 6),
                Text(
                  'Personaliza os limites do Tempo no alvo (predefinição clínica: 70–180 mg/dL, inclusive).',
                  style: tt.bodySmall,
                ),
                const SizedBox(height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Limite inferior',
                      style: tt.bodyLarge!.copyWith(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      '$low mg/dL',
                      style: tt.labelLarge!.copyWith(
                        color: p.accent,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
                Slider(
                  value: low.toDouble(),
                  min: 55,
                  max: 110,
                  divisions: 11,
                  activeColor: p.accent,
                  onChanged: (v) {
                    setModalState(() {
                      low = v.round();
                      if (high < low + 25) {
                        high = low + 25;
                      }
                    });
                  },
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Limite superior',
                      style: tt.bodyLarge!.copyWith(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      '$high mg/dL',
                      style: tt.labelLarge!.copyWith(
                        color: p.accent,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
                Slider(
                  value: high.toDouble(),
                  min: 120,
                  max: 250,
                  divisions: 26,
                  activeColor: p.accent,
                  onChanged: (v) {
                    setModalState(() {
                      high = v.round();
                      if (high < low + 25) {
                        high = low + 25;
                      }
                    });
                  },
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    TextButton(
                      onPressed: () {
                        setModalState(() {
                          low = 70;
                          high = 180;
                        });
                      },
                      child: Text(
                        'Repor 70–180',
                        style: TextStyle(color: p.textSecondary),
                      ),
                    ),
                    const Spacer(),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: p.accent,
                        foregroundColor: p.onAccent,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                      onPressed: () async {
                        await onSaved(
                          TargetRangeConfig(lowMgDl: low, highMgDl: high)
                              .sanitized(),
                        );
                        if (ctx.mounted) Navigator.of(ctx).pop();
                      },
                      child: const Text('Guardar'),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      );
    },
  );
}

String _formatClockDatePt(DateTime dt) {
  final local = dt.toLocal();
  final hh = local.hour.toString().padLeft(2, '0');
  final mm = local.minute.toString().padLeft(2, '0');
  final dd = local.day.toString().padLeft(2, '0');
  final mo = local.month.toString().padLeft(2, '0');
  return '$dd/$mo $hh:$mm';
}

Future<void> showCareLinkSourceSheet({
  required BuildContext context,
  required CareLinkService careLinkService,
  required NotificationService notificationService,
  required Future<void> Function() onUpdated,
}) async {
  final prefs = await SharedPreferences.getInstance();
  CareLinkTokenBundle? existingBundle =
      await careLinkService.loadStoredTokenBundle();
  CareLinkRefreshDiagnostics refreshDiag =
      await careLinkService.inspectStoredRefresh();

  bool useXdrip = prefs.getBool(CareLinkService.prefKeyUseXdrip) ?? false;
  final usernameCtrl = TextEditingController(
    text: prefs.getString(CareLinkService.prefKeyUsername) ??
        existingBundle?.username ??
        '',
  );
  final patientIdCtrl = TextEditingController(
    text: prefs.getString(CareLinkService.prefKeyPatientId) ?? '',
  );
  // Security: NEVER pre-fill existing raw secret/JWT tokens in the input field.
  final importCtrl = TextEditingController();
  final xdripUrlCtrl = TextEditingController(
    text: prefs.getString(CareLinkService.prefKeyXdripUrl) ??
        CareLinkService.defaultXdripUrl,
  );

  String? modalError;
  bool isTesting = false;
  bool isTestingRefresh = false;
  String? pendingRawImport;
  CareLinkTokenBundle? pendingParsed;

  if (!context.mounted) return;
  final rootPalette = AppPalette.of(context);

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: rootPalette.cardPrimary,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (ctx) {
      final p = AppPalette.of(ctx);
      final tt = Theme.of(ctx).textTheme;

      return StatefulBuilder(
        builder: (ctx, setModalState) {
          void applyImportedText(String raw, {bool syncTextField = false}) {
            final cleaned = raw.replaceFirst('\uFEFF', '').trim();
            final parsed = CareLinkService.parseLoginDataOrToken(cleaned);
            setModalState(() {
              pendingRawImport = cleaned;
              pendingParsed = parsed;
              if (syncTextField) {
                importCtrl.text = cleaned;
              } else {
                // Keep raw secret out of editable widget state when imported via file/clipboard.
                importCtrl.clear();
              }
              if (parsed?.username != null &&
                  parsed!.username!.isNotEmpty &&
                  usernameCtrl.text.trim().isEmpty) {
                usernameCtrl.text = parsed.username!;
              }
              modalError = parsed == null
                  ? 'Não foi possível ler credenciais CareLink válidas do conteúdo importado.'
                  : null;
            });
          }

          Future<void> handleTestRefresh() async {
            if (isTestingRefresh || isTesting) return;
            setModalState(() {
              isTestingRefresh = true;
              modalError = null;
            });

            final diag = await careLinkService.testRefresh();
            final updatedBundle = await careLinkService.loadStoredTokenBundle();
            if (!ctx.mounted) return;
            setModalState(() {
              refreshDiag = diag;
              existingBundle = updatedBundle;
              isTestingRefresh = false;
            });
            if (diag.isVerified) {
              await onUpdated();
            }
          }

          final pendingDiag = pendingParsed == null
              ? null
              : CareLinkService.inspectBundleRefresh(pendingParsed);

          return Padding(
            padding: EdgeInsets.only(
              left: 20,
              right: 20,
              top: 22,
              bottom: MediaQuery.of(ctx).viewInsets.bottom + 24,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Fonte CareLink & xDrip+', style: tt.titleLarge),
                  const SizedBox(height: 6),
                  Text(
                    'As credenciais OAuth2 ficam cifradas no Keystore Android e a sessão renova automaticamente enquanto autorizada.',
                    style: tt.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    activeThumbColor: p.accent,
                    title: Text(
                      'Usar xDrip+ local',
                      style: tt.bodyLarge!.copyWith(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      'Endpoint local http://127.0.0.1:17580/sgv.json',
                      style: tt.bodySmall,
                    ),
                    value: useXdrip,
                    onChanged: (val) => setModalState(() {
                      useXdrip = val;
                      modalError = null;
                    }),
                  ),
                  const SizedBox(height: 10),
                  if (useXdrip)
                    TextField(
                      controller: xdripUrlCtrl,
                      style: TextStyle(color: p.textPrimary),
                      decoration: const InputDecoration(
                        labelText: 'URL local xDrip+',
                        border: OutlineInputBorder(),
                      ),
                    )
                  else ...[
                    if (existingBundle != null) ...[
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: p.cardHero,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: p.borderSubtle),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(
                                  existingBundle!.reauthRequired
                                      ? Icons.lock_reset_rounded
                                      : refreshDiag.isVerified
                                          ? Icons.verified_user_rounded
                                          : Icons.shield_outlined,
                                  color: existingBundle!.reauthRequired ||
                                          refreshDiag.readiness ==
                                              CareLinkRefreshReadiness.failed
                                      ? p.hypoAlert
                                      : p.accent,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        existingBundle!.reauthRequired
                                            ? 'Necessária nova autenticação'
                                            : 'Sessão guardada de forma segura',
                                        style: tt.labelLarge!.copyWith(
                                          fontSize: 13.5,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '${existingBundle!.username != null ? "Conta: ${existingBundle!.username} · " : ""}Renovação: ${refreshDiag.summaryPt}',
                                        style: tt.bodySmall!.copyWith(
                                          color: refreshDiag.readiness ==
                                                      CareLinkRefreshReadiness
                                                          .incomplete ||
                                                  refreshDiag.readiness ==
                                                      CareLinkRefreshReadiness
                                                          .failed
                                              ? p.hypoAlert
                                              : p.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'Terminar sessão CareLink',
                                  onPressed: () async {
                                    await careLinkService.clearCredentials();
                                    setModalState(() {
                                      existingBundle = null;
                                      pendingRawImport = null;
                                      pendingParsed = null;
                                      importCtrl.clear();
                                    });
                                    await onUpdated();
                                    if (ctx.mounted) Navigator.of(ctx).pop();
                                  },
                                  icon: Icon(
                                    Icons.logout_rounded,
                                    color: p.hypoAlert,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                for (final field in refreshDiag.presentFields)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: p.cardPrimary,
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Text(
                                      '$field ✓',
                                      style: tt.labelSmall!.copyWith(
                                        color: p.accent,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                for (final missing in refreshDiag.missingFields)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: p.hypoSurface,
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Text(
                                      '$missing ✗',
                                      style: tt.labelSmall!.copyWith(
                                        color: p.hypoAlert,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              refreshDiag.lastVerifiedAt != null &&
                                      refreshDiag.isVerified
                                  ? '${refreshDiag.detailPt} (${_formatClockDatePt(refreshDiag.lastVerifiedAt!)})'
                                  : refreshDiag.detailPt,
                              style: tt.labelSmall!.copyWith(
                                color: p.textPrimary,
                              ),
                            ),
                            if (refreshDiag.preservedActiveSession) ...[
                              const SizedBox(height: 4),
                              Text(
                                'A sessão atual continua funcional até o access_token expirar.',
                                style: tt.labelSmall,
                              ),
                            ],
                            const SizedBox(height: 10),
                            SizedBox(
                              width: double.infinity,
                              child: OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: p.accent,
                                  side: BorderSide(color: p.borderSubtle),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(16),
                                  ),
                                ),
                                onPressed: isTestingRefresh || isTesting
                                    ? null
                                    : handleTestRefresh,
                                icon: isTestingRefresh
                                    ? SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: p.accent,
                                        ),
                                      )
                                    : const Icon(
                                        Icons.refresh_rounded,
                                        size: 16,
                                      ),
                                label: Text(
                                  isTestingRefresh
                                      ? 'A testar renovação...'
                                      : 'Testar renovação',
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: p.cardHero.withValues(alpha: 0.7),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: p.borderSubtle),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            existingBundle == null
                                ? 'Importar logindata.json'
                                : 'Substituir / Renovar manualmente (logindata.json)',
                            style: tt.labelLarge!.copyWith(color: p.accent),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Autenticação inicial gerada por carelink_carepartner_api_login.py. Os tokens são armazenados apenas no armazenamento encriptado Android.',
                            style: tt.bodySmall!.copyWith(
                              color: p.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: FilledButton.tonalIcon(
                                  style: FilledButton.styleFrom(
                                    backgroundColor: p.pillSurface,
                                    foregroundColor: p.onPillSurface,
                                  ),
                                  onPressed: () async {
                                    final clip =
                                        await Clipboard.getData('text/plain');
                                    final text = clip?.text ?? '';
                                    if (text.trim().isNotEmpty) {
                                      applyImportedText(text);
                                    } else {
                                      setModalState(() {
                                        modalError =
                                            'A área de transferência está vazia.';
                                      });
                                    }
                                  },
                                  icon: const Icon(Icons.content_paste, size: 16),
                                  label: const Text('Colar JSON',
                                      style: TextStyle(fontSize: 12)),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: FilledButton.tonalIcon(
                                  style: FilledButton.styleFrom(
                                    backgroundColor: p.accent,
                                    foregroundColor: p.onAccent,
                                  ),
                                  onPressed: () async {
                                    var content = await notificationService
                                        .tryLoadDownloadLoginData();
                                    content ??= await notificationService
                                        .pickLoginDataFile();
                                    if (content != null &&
                                        content.trim().isNotEmpty) {
                                      applyImportedText(content);
                                    } else {
                                      setModalState(() {
                                        modalError =
                                            'Nenhum ficheiro selecionado.';
                                      });
                                    }
                                  },
                                  icon: const Icon(Icons.file_open_outlined,
                                      size: 16),
                                  label: const Text('Ficheiro',
                                      style: TextStyle(fontSize: 12)),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: importCtrl,
                      obscureText: true,
                      maxLines: 1,
                      onChanged: (val) => applyImportedText(
                        val,
                        syncTextField: true,
                      ),
                      style: TextStyle(color: p.textPrimary, fontSize: 13),
                      decoration: const InputDecoration(
                        labelText: 'Colar logindata.json manualmente (oculto)',
                        hintText:
                            'Opcional se usares Ficheiro ou Colar JSON acima',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    if (pendingParsed != null && pendingDiag != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        'Pronto para guardar • Utilizador: ${pendingParsed!.username ?? "--"} • Renovação: ${pendingDiag.summaryPt}',
                        style: tt.bodySmall!.copyWith(
                          color: pendingDiag.missingFields.isEmpty
                              ? p.accent
                              : p.hypoAlert,
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    TextField(
                      controller: usernameCtrl,
                      style: TextStyle(color: p.textPrimary),
                      decoration: const InputDecoration(
                        labelText: 'Utilizador CareLink EU',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: patientIdCtrl,
                      style: TextStyle(color: p.textPrimary),
                      decoration: const InputDecoration(
                        labelText: 'ID do paciente (opcional para CarePartner)',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ],
                  if (modalError != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: p.hypoSurface,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Text(
                        modalError!,
                        style: tt.bodySmall!.copyWith(color: p.hypoText),
                      ),
                    ),
                  ],
                  const SizedBox(height: 18),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: p.accent,
                        foregroundColor: p.onAccent,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(20),
                        ),
                      ),
                      onPressed: isTesting
                          ? null
                          : () async {
                              setModalState(() {
                                isTesting = true;
                                modalError = null;
                              });

                              try {
                                await prefs.setBool(
                                  CareLinkService.prefKeyUseXdrip,
                                  useXdrip,
                                );
                                await prefs.setString(
                                  CareLinkService.prefKeyXdripUrl,
                                  xdripUrlCtrl.text.trim(),
                                );
                                await prefs.setString(
                                  CareLinkService.prefKeyUsername,
                                  usernameCtrl.text.trim(),
                                );
                                await prefs.setString(
                                  CareLinkService.prefKeyPatientId,
                                  patientIdCtrl.text.trim(),
                                );

                                final newRaw =
                                    (pendingRawImport ?? importCtrl.text).trim();
                                if (!useXdrip && newRaw.isNotEmpty) {
                                  await careLinkService.saveRawLoginData(
                                    newRaw,
                                    usernameOverride: usernameCtrl.text.trim(),
                                  );
                                }

                                final hasSession = await careLinkService
                                        .loadStoredTokenBundle() !=
                                    null;
                                if (useXdrip || hasSession) {
                                  await careLinkService.fetchLatestTelemetry(
                                    throwOnError: true,
                                  );
                                }
                                await onUpdated();
                                if (ctx.mounted) Navigator.of(ctx).pop();
                              } catch (e) {
                                setModalState(() {
                                  isTesting = false;
                                  modalError = CareLinkService.sanitizeErrorText(
                                    e.toString(),
                                  );
                                });
                              }
                            },
                      child: Text(
                        isTesting
                            ? 'A validar ligação...'
                            : 'Guardar e testar ligação',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
    },
  );
}

Future<void> showGeminiApiKeySheet({
  required BuildContext context,
  required GeminiAssistantService assistantService,
  required Future<void> Function() onUpdated,
}) async {
  var hasKey = await assistantService.hasApiKey();
  var diag = await assistantService.loadDiagnostics();
  final keyCtrl = TextEditingController();
  if (!context.mounted) return;
  final rootPalette = AppPalette.of(context);

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: rootPalette.cardPrimary,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (ctx) {
      var isTesting = false;
      return StatefulBuilder(
        builder: (ctx, setModalState) {
          final p = AppPalette.of(ctx);
          final tt = Theme.of(ctx).textTheme;

          return Padding(
            padding: EdgeInsets.only(
              left: 20,
              right: 20,
              top: 22,
              bottom: MediaQuery.of(ctx).viewInsets.bottom + 24,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Chave API Google Gemini', style: tt.titleLarge),
                const SizedBox(height: 6),
                Text(
                  hasKey
                      ? 'Chave API guardada de forma cifrada no Keystore Android (cabeçalho X-goog-api-key). Podes testar a ligação, substituí-la ou removê-la.'
                      : 'Insere a tua chave API Google Gemini para ativar respostas conversacionais contextuais (armazenada apenas de forma cifrada no dispositivo).',
                  style: tt.bodySmall,
                ),
                if (diag != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: diag!.isOk ? p.cardHero : p.hypoSurface,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: diag!.isOk
                            ? p.okGreen.withValues(alpha: 0.45)
                            : p.hypoAlert.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          diag!.isOk
                              ? Icons.check_circle_rounded
                              : Icons.error_outline_rounded,
                          size: 18,
                          color: diag!.isOk ? p.okGreen : p.hypoAlert,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            diag!.isOk
                                ? 'Ligação ativa · HTTP 200 (${diag!.activeModel ?? "gemini-flash-latest"})'
                                : 'HTTP ${diag!.lastHttpStatus ?? "Rede"}: ${diag!.lastErrorReason ?? "Falha na verificação"}',
                            style: tt.labelMedium!.copyWith(
                              color: diag!.isOk ? p.textPrimary : p.hypoText,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                TextField(
                  controller: keyCtrl,
                  obscureText: true,
                  style: TextStyle(color: p.textPrimary, fontSize: 13.5),
                  decoration: const InputDecoration(
                    labelText: 'Nova chave API Google Gemini',
                    hintText: 'AQ.... ou AIza...',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    if (hasKey)
                      TextButton(
                        onPressed: isTesting
                            ? null
                            : () async {
                                await assistantService.clearApiKey();
                                await onUpdated();
                                if (ctx.mounted) Navigator.of(ctx).pop();
                              },
                        child: Text(
                          'Remover',
                          style: TextStyle(color: p.hypoAlert),
                        ),
                      ),
                    const Spacer(),
                    OutlinedButton.icon(
                      onPressed: isTesting
                          ? null
                          : () async {
                              setModalState(() => isTesting = true);
                              final raw = keyCtrl.text.trim();
                              if (raw.isNotEmpty) {
                                await assistantService.saveApiKey(raw);
                                keyCtrl.clear();
                                hasKey = await assistantService.hasApiKey();
                                await onUpdated();
                              }
                              final nextDiag =
                                  await assistantService.testApiConnection();
                              if (ctx.mounted) {
                                setModalState(() {
                                  diag = nextDiag;
                                  isTesting = false;
                                });
                              }
                            },
                      style: OutlinedButton.styleFrom(
                        foregroundColor: p.accent,
                        side: BorderSide(color: p.borderSubtle),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                      icon: isTesting
                          ? SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: p.accent,
                              ),
                            )
                          : const Icon(Icons.wifi_tethering_rounded, size: 16),
                      label: Text(isTesting ? 'A testar...' : 'Testar'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: p.accent,
                        foregroundColor: p.onAccent,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                      onPressed: isTesting
                          ? null
                          : () async {
                              final raw = keyCtrl.text.trim();
                              if (raw.isNotEmpty) {
                                setModalState(() => isTesting = true);
                                await assistantService.saveApiKey(raw);
                                await assistantService.testApiConnection();
                                await onUpdated();
                              }
                              if (ctx.mounted) Navigator.of(ctx).pop();
                            },
                      child: const Text('Guardar'),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      );
    },
  );
}
