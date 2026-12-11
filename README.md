<div align="center">

# 💧 MiniMed Pixel Bridge

**Ponte de telemetria em tempo real para Medtronic MiniMed™ 780G, Google Health Connect, Fitbit, Widget Material You, Assistente Inteligente Gemini AI e Sistema SOS 112.**

![Flutter](https://img.shields.io/badge/Flutter-3.x-02569B?style=for-the-badge&logo=flutter&logoColor=white)
![Android](https://img.shields.io/badge/Android-14%2B%20%7C%20Pixel-3DDC84?style=for-the-badge&logo=android&logoColor=black)
![Kotlin](https://img.shields.io/badge/Kotlin-Native%20Services-7F52FF?style=for-the-badge&logo=kotlin&logoColor=white)
![Health Connect](https://img.shields.io/badge/Google-Health%20Connect-4285F4?style=for-the-badge&logo=google&logoColor=white)
![Gemini AI](https://img.shields.io/badge/Google-Gemini%20AI-8E75B2?style=for-the-badge&logo=google-gemini&logoColor=white)

</div>

---

## ✨ Funcionalidades Principais

### 📊 Monitorização em Tempo Real (`Live`)
- **Multi-fonte inteligente**: combina **CareLink Cloud (EU/US com OAuth2 automático e cache de perfil)**, **xDrip+ local**, **NotificationListener** e **Accessibility Screen Reader** (da app MiniMed Mobile, incluindo estado de suspensão SmartGuard) com deduplicação por prioridade de origem.
- **Gráfico de glicose suave e honesto**:
  - Curva suavizada a 120 Hz com sombreado da zona-alvo (`70–180 mg/dL` configurável) e tooltips dinâmicos sem corte.
  - **Quebra automática de lacunas (`> 15 min`)**: nunca inventa nem interpola valores quando o sensor falhou ou não existem leituras na bomba.
  - Sobreposição de **medições manuais do medidor (GS)**, **hidratos (g)** e **bólus (U)**.
- **Avisos reais de sensor**: apresenta alertas claros para *Atualizar sensor*, *Mudar sensor*, *Sensor a aquecer*, *Calibração / GS necessária*, *Sinal do sensor perdido* e *Erro no sensor* — **excluindo automaticamente** leituras avariadas das médias e do gráfico.
- **Previsão a 30 minutos otimizada**: regressão exponencialmente ponderada sobre janela deslizante memoizada ($O(\log N + K)$) integrada no painel `Live` com o **Assistente de Descida**.

### 🚨 Emergência SOS (Hipoglicemia Grave ≤ 40 mg/dL, SMS + GPS, Sirene & Voz IA 112)
- **Regra única e rigorosa de disparo**: dispara automaticamente **apenas** quando a leitura real e atual (`≤ 15 min`) do sensor atinge **`≤ 40 mg/dL`** ou **`LOW` (`SEVERE_LOW_SG`)** — nunca por previsão de 30 minutos e nunca com alertas antigos em cache — ou manualmente pelo botão discreto **`SOS`** na barra superior.
- **Máquina de estados linear em 4 etapas num único ecrã**:
  1. **Pré-aviso (`15s`)**: *"Zé, estás consciente?"* com botão verde gigante **`ESTOU BEM — CANCELAR`** e atalho **`Avisar pais agora`**.
  2. **1.º SMS + Espera (`10 min`)**: envia SMS automático (relatório clínico Gemini AI / fallback determinístico + link **Google Maps GPS**) aos contactos ativos (Mãe e Pai) e inicia contagem `10:00` com botão gigante de cancelamento.
  3. **Sirene de Alarme (`15s`)**: ao fim de 10 minutos sem resposta, toca sirene nativa em `STREAM_ALARM` a 100% + vibração contínua durante 15 segundos para alertar quem estiver por perto (**`PARAR SIRENE — ESTOU BEM`**).
  4. **Escalada `112` + Voz IA PT-PT**: envia **2.º SMS urgente com GPS** aos pais, abre o marcador nativo **`112`** e ativa **Voz IA (`TextToSpeech` PT-PT)** em alta voz com guião clínico no ecrã para encaminhamento imediato da PSP/GNR ao **INEM / CODU** (incluindo perfil médico editável, ex.: *homem de 18 anos, diabético tipo 1 e celíaco — não administrar glúten*).
- **Deteção nativa em segundo plano**: tanto o `WorkManager` como os serviços nativos Kotlin (`MinimedNotificationListenerService` e `MinimedUiScraperService`) emitem notificação Android de emergência de máxima prioridade (`fullScreenIntent` + ação `Ligar 112`) mesmo com a app fechada.

### 🤖 Assistente Inteligente & Alertas Proativos de Descida (`Assistente`)
- **Deteção automática de descidas que a bomba não trava sozinha**:
  - Avalia continuamente descida ativa + **suspensão SmartGuard**, **insulina ativa (IOB)**, **exercício físico (Fitbit / manual)** e **Modo Álcool recente**.
  - Envia mensagem proativa no chat + notificação prioritária com **previsão a 30 min** e **sugestão orientativa de hidratos rápidos** (e lentos após estabilizar).
- **Chatbot conversacional com Google Gemini (`X-goog-api-key`)**: usa `gemini-flash-latest` (com fallback automático para `gemini-flash-lite-latest` e diagnóstico HTTP sanitizado no modal da chave) + motor **offline determinístico** de reserva.

### 🏃 Modo Desporto & Fitbit (`Desporto`)
- Lê treinos, frequência cardíaca, FC em repouso, calorias ativas, passos e sono via **Google Health Connect**.
- Distingue **Treino em curso**, **Recuperação pós-treino (até 6h)** e **Sem treino**, além de controlo manual de sessão.

### 📈 Métricas Clínicas (`Métricas`)
- **Tempo no Alvo (TIR / TBR / TAR)** ponderado no tempo para **24 horas**, **7 dias** e **14 dias**, com cobertura de dados e cronómetro contínuo no alvo.
- **HbA1c estimada (GMI) sempre a 30 dias**: lê invariavelmente os últimos **30 dias** de histórico válido (persistência compacta $O(N)$ de 31 dias + backfill do Health Connect), excluindo falhas de sensor.
- **Registos detalhados**: bólus recentes, hidratos/refeições, medições capilares do medidor (GS), desvio-padrão, CV% e Auto-Basal SmartGuard.

### 🎨 Experiência Pixel, Widget & Notificação Contínua
- **Arranque instantâneo e atualização imediata**: atualiza a UI, o Widget Material You e a notificação contínua logo após a Fase 1 (CareLink) sem bloquear à espera do Health Connect.
- **Widget nativo com limiares configuráveis**: respeita o intervalo-alvo personalizado (`target_low_mgdl` / `target_high_mgdl`, fallback `70–180 mg/dL`), preservado mesmo ao limpar a cache local.

---

## 🏗️ Arquitetura do Projeto

```text
lib/
├── main.dart                           # Bootstrap paralelo instantâneo + WorkManager diferido
├── models/
│   └── pump_telemetry.dart             # Modelos SG (memoização O(log N)), Bólus, Refeições, GS, Alertas
├── screens/
│   ├── dashboard_screen.dart           # Coordenador leve de estado, sincronização e navegação
│   └── tabs/
│       ├── live_tab.dart               # Aba Live (Hero SG, Gráfico 120Hz, Previsão 30m, Eventos 24h)
│       ├── sport_tab.dart              # Aba Desporto (Risco glicémico, Treino manual, Fitbit 24h)
│       ├── metrics_tab.dart            # Aba Métricas (TIR 24h/7d/14d, HbA1c 30d, Bólus/HC/GS, CV%)
│       ├── config_tab.dart             # Aba Config (Tema, Diagnóstico Health Connect, Permissões, SOS)
│       └── tab_shared_widgets.dart     # Grelhas de métricas e componentes partilhados entre abas
├── services/
│   ├── carelink_service.dart           # OAuth2 auto-refresh (Auth0/MAG), cache /users/me, parser v11/v13
│   ├── emergency_alert_service.dart    # Regra SOS ≤ 40 mg/dL não-stale, SMS + GPS, Sirene & Guião 112
│   ├── gemini_assistant_service.dart   # Gemini API (X-goog-api-key), diagnóstico HTTP e fallback local
│   ├── health_connect_service.dart     # Escrita BG/Nutrição com filas retry + leitura Fitbit & 30d BG
│   ├── glucose_prediction_service.dart # Previsão 30 min sobre janela recente de 55 min
│   ├── sport_prediction_service.dart   # Avaliação de exercício ativo e recuperação pós-treino
│   ├── time_in_range_service.dart      # TIR ponderado no tempo + streak contínuo
│   ├── telemetry_history_store.dart    # Persistência compacta 31d (SG, Bólus, Refeições, GS, Álcool)
│   ├── notification_service.dart       # Bridge MethodChannel/EventChannel + fusão de suspensão nativa
│   ├── background_service.dart         # Sincronização WorkManager headless-safe + sinalização SOS nativa
│   └── widget_service.dart             # Sincronização com HomeWidget & notificação contínua
├── theme/
│   └── app_theme.dart                  # Material You Dynamic Color + Espresso + Inter
└── widgets/
    ├── assistant_chat_tab.dart         # Interface do Chatbot + Modo Álcool + contexto em tempo real
    ├── emergency_sos_widgets.dart      # Máquina de estados SOS (15s -> 10m -> 15s -> 112) & Config SOS
    ├── glucose_chart_card.dart         # Gráfico smooth com quebra de lacunas e tooltips dinâmicos
    ├── motion_widgets.dart             # Shimmer, ondas de loading, pulso live, transições 120 Hz
    ├── settings_modals.dart            # Modais CareLink/xDrip+, Intervalo-alvo e Chave Gemini (c/ teste)
    └── tir_ring_painter.dart           # Anel TIR animado em CustomPainter

android/app/src/main/kotlin/com/minimed/bridge/minimed_pixel_bridge/
├── MainActivity.kt                     # Canais Flutter, permissões, file picker & BuildConfig bridge
├── EmergencyAudioHelper.kt             # Sirene STREAM_ALARM 100% + vibração, TTS PT-PT & GPS/Geocoder
├── MinimedNotificationListenerService.kt # Listener MiniMed Mobile (EU/US) + deteção SOS nativa
├── MinimedUiScraperService.kt          # AccessibilityService (SG, IOB, Bólus, HC, GS, Suspensão, SOS)
├── MinimedRichNotificationService.kt   # Notificação contínua silenciosa + alarme SOS fullScreenIntent
└── MinimedWidgetProvider.kt            # AppWidgetProvider nativo com limiares configuráveis
```

---

## 🚀 Configuração e Execução

### 1. Pré-requisitos
- Flutter SDK (`Dart ^3.13.5`)
- Android SDK (`compileSdk 36`, `minSdk 28`) & Java 17

### 2. Credenciais Locais (seguras e ignoradas pelo Git)
- **CareLink EU/US**: gera o `logindata.json` e importa-o na app em **Config → CareLink / xDrip+**. Os tokens ficam cifrados no Android Keystore (`FlutterSecureStorage`) e renovam automaticamente.
- **Google Gemini API Key & Contactos Locais**:
  - Podes gerir e testar a chave na app (**Config → Assistente Gemini → Testar**) e editar contactos em **Config → Emergência SOS**, ou
  - Definir localmente em `android/local.properties` (ignorado pelo Git):
    ```properties
    gemini.api.key=A_TUA_CHAVE_AQUI
    emergency.mom.phone=+351XXXXXXXXX
    emergency.dad.phone=+351XXXXXXXXX
    ```

### 3. Executar e Testar
```bash
# Instalar dependências
flutter pub get

# Análise estática Dart (0 erros / 0 avisos)
dart analyze lib test

# Correr todos os testes Flutter (unitários e widgets)
flutter test

# Testes unitários Kotlin (Android)
cd android && ./gradlew :app:testDebugUnitTest --no-daemon
```

---

## ⚠️ Aviso Clínico e de Segurança
> Esta aplicação é um projeto pessoal de apoio à visualização e análise de telemetria da **Medtronic MiniMed™ 780G**.
> - **Não é um dispositivo médico certificado** e não substitui os alertas oficiais da bomba nem as orientações do teu endocrinologista.
> - As previsões a 30 minutos e sugestões de hidratos do Assistente são **meramente orientativas**; confirma sempre com medição capilar (GS) em caso de sintomas ou falha do sensor.
> - Nunca commites `logindata.json`, `local.properties`, números pessoais ou chaves API no repositório Git.
