import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../models/pump_telemetry.dart';
import '../services/gemini_assistant_service.dart';
import '../services/glucose_prediction_service.dart';
import '../services/sport_prediction_service.dart';
import '../services/telemetry_history_store.dart';
import '../theme/app_theme.dart';
import 'motion_widgets.dart';

class AssistantChatTab extends StatefulWidget {
  final PumpTelemetry telemetry;
  final GlucosePredictionResult prediction30m;
  final SportEvaluationResult sportEval;
  final ProactiveDropAssessment dropAssessment;
  final AlcoholContext? alcoholContext;
  final List<AssistantChatMessage> messages;
  final bool isSending;
  final bool hasGeminiKey;
  final ValueChanged<String> onSendMessage;
  final ValueChanged<AlcoholContext?> onAlcoholChanged;
  final VoidCallback onOpenApiKeySettings;
  final VoidCallback onClearChat;

  const AssistantChatTab({
    super.key,
    required this.telemetry,
    required this.prediction30m,
    required this.sportEval,
    required this.dropAssessment,
    required this.alcoholContext,
    required this.messages,
    required this.isSending,
    required this.hasGeminiKey,
    required this.onSendMessage,
    required this.onAlcoholChanged,
    required this.onOpenApiKeySettings,
    required this.onClearChat,
  });

  @override
  State<AssistantChatTab> createState() => _AssistantChatTabState();
}

class _AssistantChatTabState extends State<AssistantChatTab> {
  final TextEditingController _inputCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();

  static const List<String> _quickPrompts = [
    'Quantos hidratos devo comer agora?',
    'Analisa a minha tendência atual',
    'Consumi álcool — que cuidados ter?',
    'Estou a fazer exercício e a descer',
  ];

  @override
  void didUpdateWidget(covariant AssistantChatTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.messages.length != oldWidget.messages.length ||
        widget.isSending != oldWidget.isSending) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scrollCtrl.hasClients) {
          _scrollCtrl.animateTo(
            _scrollCtrl.position.maxScrollExtent,
            duration: const Duration(milliseconds: 320),
            curve: Curves.easeOutQuart,
          );
        }
      });
    }
  }

  @override
  void dispose() {
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _submit(String text) {
    final clean = text.trim();
    if (clean.isEmpty || widget.isSending) return;
    HapticFeedback.lightImpact();
    _inputCtrl.clear();
    widget.onSendMessage(clean);
  }

  Future<void> _showAlcoholPickerSheet() async {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;
    final current = widget.alcoholContext;
    final now = DateTime.now();
    final isActive = current != null && current.isActiveAt(now);

    int drinks = current?.estimatedDrinks ?? 2;

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.cardPrimary,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(22, 22, 22, 28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.local_bar_rounded, color: p.hyperAlert),
                      const SizedBox(width: 10),
                      Text('Modo Álcool Recente', style: tt.titleLarge),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'O álcool bloqueia a libertação de glicose pelo fígado até 16h depois. Ao ativar, o assistente baixa o limiar de aviso e adapta a sugestão de hidratos rápidos e lentos.',
                    style: tt.bodySmall,
                  ),
                  const SizedBox(height: 16),
                  Text('Quantidade aproximada', style: tt.labelLarge),
                  const SizedBox(height: 8),
                  AnimatedPillSelector<int>(
                    options: const [1, 2, 3, 4],
                    selected: drinks,
                    expandEqually: true,
                    labelBuilder: (d) => d == 4 ? '4+' : '$d',
                    onSelected: (v) => setModalState(() => drinks = v),
                  ),
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      if (isActive)
                        TextButton(
                          onPressed: () {
                            widget.onAlcoholChanged(null);
                            Navigator.of(ctx).pop();
                          },
                          child: Text(
                            'Desativar',
                            style: TextStyle(color: p.hypoAlert),
                          ),
                        ),
                      const Spacer(),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: p.accent,
                          foregroundColor: p.onAccent,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        onPressed: () {
                          widget.onAlcoholChanged(
                            AlcoholContext(
                              consumedAt: DateTime.now().toUtc(),
                              estimatedDrinks: drinks,
                            ),
                          );
                          Navigator.of(ctx).pop();
                        },
                        icon: const Icon(Icons.check_rounded, size: 18),
                        label: Text(
                          isActive ? 'Atualizar registo' : 'Ativar aviso álcool',
                        ),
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

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;
    final now = DateTime.now();
    final isAlcoholActive =
        widget.alcoholContext != null && widget.alcoholContext!.isActiveAt(now);
    final assessment = widget.dropAssessment;

    return Column(
      children: [
        // Live Telemetry & Context Control Strip
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
          child: TactileCard(
            color: p.cardHero,
            borderRadius: 24,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(7),
                      decoration: BoxDecoration(
                        color: p.accent.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        Icons.auto_awesome_rounded,
                        color: p.accent,
                        size: 17,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Assistente MiniMed 780G',
                            style: tt.titleMedium,
                          ),
                          Text(
                            widget.hasGeminiKey
                                ? 'Gemini AI ligado · contexto 780G em tempo real'
                                : 'Modo offline local · toca na chave para Gemini',
                            style: tt.labelSmall,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Configurar chave Gemini',
                      onPressed: widget.onOpenApiKeySettings,
                      icon: Icon(
                        Icons.key_rounded,
                        size: 19,
                        color: widget.hasGeminiKey ? p.accent : p.textSecondary,
                      ),
                    ),
                    if (widget.messages.isNotEmpty)
                      IconButton(
                        tooltip: 'Limpar conversa',
                        onPressed: widget.onClearChat,
                        icon: Icon(
                          Icons.delete_sweep_outlined,
                          size: 19,
                          color: p.textSecondary,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _ContextBadge(
                      icon: Icons.water_drop_rounded,
                      label: widget.telemetry.sgValue != null
                          ? '${widget.telemetry.sgValue} ${widget.telemetry.trendArrow}'
                          : 'Sem SG',
                      tint: p.accent,
                    ),
                    if (assessment.predicted30mSg != null)
                      _ContextBadge(
                        icon: Icons.schedule_rounded,
                        label: '30m: ~${assessment.predicted30mSg}',
                        tint: assessment.shouldWarn ? p.hypoAlert : p.chartLine,
                      ),
                    if (widget.telemetry.activeInsulin != null)
                      _ContextBadge(
                        icon: Icons.vaccines_rounded,
                        label:
                            'IOB ${widget.telemetry.activeInsulin!.toStringAsFixed(1).replaceAll('.', ',')}U',
                        tint: p.textSecondary,
                      ),
                    if (widget.telemetry.isPumpSuspended)
                      _ContextBadge(
                        icon: Icons.pause_circle_rounded,
                        label: 'Bomba suspensa',
                        tint: p.hypoAlert,
                        emphasized: true,
                      ),
                    if (widget.sportEval.isExerciseActiveOrRecovery)
                      _ContextBadge(
                        icon: Icons.directions_run_rounded,
                        label: widget.sportEval.state.labelPt,
                        tint: p.hyperAlert,
                        emphasized: true,
                      ),
                    GestureDetector(
                      onTap: _showAlcoholPickerSheet,
                      child: _ContextBadge(
                        icon: Icons.local_bar_rounded,
                        label: isAlcoholActive
                            ? 'Álcool (${widget.alcoholContext!.elapsedLabelPtAt(now)})'
                            : '+ Avisar álcool',
                        tint: isAlcoholActive ? p.hyperAlert : p.accent,
                        emphasized: isAlcoholActive,
                        interactive: true,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),

        // Live Drop Risk Alert Strip when falling
        if (assessment.isNotable)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: TactileCard(
              color: assessment.shouldWarn ? p.hypoSurface : p.hyperSurface,
              borderColor:
                  (assessment.shouldWarn ? p.hypoAlert : p.hyperAlert)
                      .withValues(alpha: 0.42),
              borderRadius: 20,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              child: Row(
                children: [
                  Icon(
                    assessment.shouldWarn
                        ? Icons.warning_amber_rounded
                        : Icons.trending_down_rounded,
                    color: assessment.shouldWarn ? p.hypoAlert : p.hyperAlert,
                    size: 20,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          assessment.headlinePt,
                          style: tt.labelLarge!.copyWith(
                            color: assessment.shouldWarn
                                ? p.hypoAlert
                                : p.hyperAlert,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          assessment.summaryPt,
                          style: tt.bodySmall!.copyWith(
                            color: assessment.shouldWarn
                                ? p.hypoText
                                : p.hyperText,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),

        // Chat Feed
        Expanded(
          child: widget.messages.isEmpty
              ? _buildEmptyAssistantState(p, tt)
              : ListView.builder(
                  controller: _scrollCtrl,
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
                  itemCount:
                      widget.messages.length + (widget.isSending ? 1 : 0),
                  itemBuilder: (context, index) {
                    if (index == widget.messages.length) {
                      return const Padding(
                        padding: EdgeInsets.only(top: 6),
                        child: _TypingBubble(),
                      );
                    }
                    final msg = widget.messages[index];
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: AnimatedSectionEntrance(
                        delayMs: 0,
                        duration: const Duration(milliseconds: 300),
                        child: _ChatBubble(message: msg),
                      ),
                    );
                  },
                ),
        ),

        // Quick Prompts Row
        SizedBox(
          height: 38,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: _quickPrompts.length,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (context, idx) {
              final prompt = _quickPrompts[idx];
              return ActionChip(
                backgroundColor: p.cardPrimary,
                side: BorderSide(color: p.borderSubtle),
                label: Text(
                  prompt,
                  style: tt.labelSmall!.copyWith(color: p.textPrimary),
                ),
                onPressed: widget.isSending ? null : () => _submit(prompt),
              );
            },
          ),
        ),
        const SizedBox(height: 8),

        // Input Composer
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _inputCtrl,
                    enabled: !widget.isSending,
                    textInputAction: TextInputAction.send,
                    onSubmitted: _submit,
                    style: tt.bodyLarge,
                    decoration: InputDecoration(
                      hintText: 'Pergunta sobre hidratos, descidas, treino ou álcool...',
                      hintStyle: tt.bodySmall,
                      filled: true,
                      fillColor: p.cardPrimary,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(22),
                        borderSide: BorderSide(color: p.borderSubtle),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(22),
                        borderSide: BorderSide(color: p.borderSubtle),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(22),
                        borderSide: BorderSide(color: p.accent, width: 1.4),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: p.accent,
                    foregroundColor: p.onAccent,
                    shape: const CircleBorder(),
                    padding: const EdgeInsets.all(14),
                  ),
                  onPressed: widget.isSending
                      ? null
                      : () => _submit(_inputCtrl.text),
                  child: const Icon(Icons.send_rounded, size: 20),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyAssistantState(AppPalette p, TextTheme tt) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: p.cardHero,
                shape: BoxShape.circle,
                border: Border.all(color: p.accent.withValues(alpha: 0.35)),
              ),
              child: Icon(
                Icons.auto_awesome_rounded,
                color: p.accent,
                size: 30,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'Acompanhamento ativo de descidas',
              style: tt.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 6),
            Text(
              'Eu monitorizo a tua glicose, previsão a 30 min, suspensão da 780G, insulina ativa, exercício Fitbit e álcool recente. Se a bomba não conseguir travar uma descida sozinha, envio-te um aviso com sugestão orientativa de hidratos.',
              style: tt.bodySmall,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

class _ContextBadge extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color tint;
  final bool emphasized;
  final bool interactive;

  const _ContextBadge({
    required this.icon,
    required this.label,
    required this.tint,
    this.emphasized = false,
    this.interactive = false,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: emphasized
            ? tint.withValues(alpha: 0.18)
            : p.cardSubtle.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: emphasized || interactive
              ? tint.withValues(alpha: 0.45)
              : p.borderSubtle,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: tint),
          const SizedBox(width: 5),
          Text(
            label,
            style: tt.labelSmall!.copyWith(
              color: emphasized ? tint : p.textPrimary,
              fontWeight: emphasized ? FontWeight.w600 : FontWeight.w500,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _ChatBubble extends StatelessWidget {
  final AssistantChatMessage message;

  const _ChatBubble({required this.message});

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;
    final bool isUser = message.isUser;
    final bool isAlert = message.isProactiveAlert;

    final Color bg = isUser
        ? p.accent
        : (isAlert ? p.hypoSurface : p.cardPrimary);
    final Color fg = isUser
        ? p.onAccent
        : (isAlert ? p.hypoText : p.textPrimary);
    final Color border = isUser
        ? Colors.transparent
        : (isAlert ? p.hypoAlert.withValues(alpha: 0.45) : p.borderSubtle);

    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.84,
        ),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(20),
              topRight: const Radius.circular(20),
              bottomLeft: Radius.circular(isUser ? 20 : 6),
              bottomRight: Radius.circular(isUser ? 6 : 20),
            ),
            border: Border.all(color: border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (isAlert) ...[
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.warning_amber_rounded,
                        size: 14, color: p.hypoAlert),
                    const SizedBox(width: 5),
                    Text(
                      'Aviso automático de descida',
                      style: tt.labelSmall!.copyWith(
                        color: p.hypoAlert,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
              ],
              Text(
                message.text.replaceAll('**', ''),
                style: tt.bodyMedium!.copyWith(
                  color: fg,
                  height: 1.42,
                ),
              ),
              const SizedBox(height: 6),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    DateFormat('HH:mm').format(message.timestamp.toLocal()),
                    style: tt.labelSmall!.copyWith(
                      fontSize: 10,
                      color: isUser
                          ? p.onAccent.withValues(alpha: 0.75)
                          : p.textMuted,
                    ),
                  ),
                  if (!isUser) ...[
                    const SizedBox(width: 6),
                    Text(
                      message.poweredByGemini ? '· Gemini' : '· Local',
                      style: tt.labelSmall!.copyWith(
                        fontSize: 10,
                        color: p.textMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TypingBubble extends StatefulWidget {
  const _TypingBubble();

  @override
  State<_TypingBubble> createState() => _TypingBubbleState();
}

class _TypingBubbleState extends State<_TypingBubble>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: p.cardPrimary,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: p.borderSubtle),
        ),
        child: AnimatedBuilder(
          animation: _ctrl,
          builder: (context, _) {
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: List.generate(3, (i) {
                final phase = (_ctrl.value * 2 * math.pi) - (i * 0.9);
                final dy = -3.0 * math.max(0.0, math.sin(phase));
                return Padding(
                  padding: EdgeInsets.only(right: i < 2 ? 6 : 0),
                  child: Transform.translate(
                    offset: Offset(0, dy),
                    child: Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: p.accent,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                );
              }),
            );
          },
        ),
      ),
    );
  }
}
