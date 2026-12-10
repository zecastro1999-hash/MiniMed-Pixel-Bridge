<div align="center">

# 💧 MiniMed Pixel Bridge

**Ponte de telemetria em tempo real para Medtronic MiniMed™ 780G, Google Health Connect, Fitbit, Widget Material You e Assistente Inteligente com Gemini AI.**

![Flutter](https://img.shields.io/badge/Flutter-3.x-02569B?style=for-the-badge&logo=flutter&logoColor=white)
![Android](https://img.shields.io/badge/Android-14%2B%20%7C%20Pixel-3DDC84?style=for-the-badge&logo=android&logoColor=black)
![Kotlin](https://img.shields.io/badge/Kotlin-Native%20Services-7F52FF?style=for-the-badge&logo=kotlin&logoColor=white)
![Health Connect](https://img.shields.io/badge/Google-Health%20Connect-4285F4?style=for-the-badge&logo=google&logoColor=white)
![Gemini AI](https://img.shields.io/badge/Google-Gemini%20AI-8E75B2?style=for-the-badge&logo=google-gemini&logoColor=white)

</div>

---

## ✨ Funcionalidades Principais

### 📊 Monitorização em Tempo Real (`Live`)
- **Multi-fonte inteligente**: combina **CareLink Cloud (EU/US com OAuth2 automático)**, **xDrip+ local**, **NotificationListener** e **Accessibility Screen Reader** (da app MiniMed Mobile) com deduplicação por prioridade de origem.
- **Gráfico de glicose suave e honesto**:
  - Curva suavizada a 120 Hz com sombreado da zona-alvo (`70–180 mg/dL` configurável) e tooltips com hora exata.
  - **Quebra automática de lacunas (`> 15 min`)**: nunca inventa nem interpola valores quando o sensor falhou ou não existem leituras na bomba.
  - Sobreposição de **medições manuais do medidor (GS)**, **hidratos (g)** e **bólus (U)**.
- **Avisos reais de sensor**: apresenta alertas claros para *Atualizar sensor*, *Mudar sensor*, *Sensor a aquecer*, *Calibração / GS necessária*, *Sinal do sensor perdido* e *Erro no sensor* — **excluindo automaticamente** leituras avariadas das médias e do gráfico.
- **Previsão a 30 minutos consolidada**: regressão exponencialmente ponderada integrada no painel `Live` com o **Assistente de Descida** (aviso proativo, hidratos orientativos e acesso direto ao Assistente ou SOS quando necessário).

### 🚨 Emergência SOS (Hipoglicemia Grave, SMS IA aos Pais & 112)
- **Deteção de hipoglicemia grave / risco de desmaio**: dispara automaticamente quando a glicemia atinge o limiar configurado (20–70 mg/dL, predefinido em 54 mg/dL porque o sensor Guardian 4 tem piso físico nos 40 mg/dL / `LOW`), quando a bomba sinaliza `LOW / <40`, ou manualmente pelo botão **SOS** na barra superior.
- **Contagem decrescente de consciência (*Dead-Man's Switch*)**: abre um aviso urgente (*"estás consciente?"*, 30/60/90 s) com opção de cancelar se estiveres bem.
- **Relatório clínico gerado por Gemini AI via SMS**: se a contagem terminar sem resposta (ex.: desmaio) ou tocares em enviar agora, a IA gera um relatório claro (*"ATENÇÃO: Mensagem automatizada..."*) com glicemia, previsão 30 min, suspensão da bomba, IOB, exercício e álcool — com **fallback offline instantâneo** se não houver internet — e envia SMS via Android `SmsManager` aos contactos configurados (ex.: Mãe e Pai).
- **Acesso 1-toque ao 112**: tanto no ecrã SOS como na notificação de alarme Android (o Android exige 1 toque no marcador nativo para chamadas de emergência ao `112`).

### 🤖 Assistente Inteligente & Alertas Proativos de Descida (`Assistente`)
- **Deteção automática de descidas que a bomba não trava sozinha**:
  - Verifica continuamente se a glicose está a descer, se a **780G já suspendeu a insulina** (*Suspensão antes/por baixa*), a **insulina ativa (IOB)**, o **exercício físico (Fitbit / manual)** e o **Modo Álcool recente**.
  - Envia automaticamente uma **mensagem de aviso no chat** + **notificação prioritária Android** com a **previsão a 30 min** e uma **sugestão orientativa de hidratos rápidos** (com reforço de hidratos lentos quando há álcool ou exercício).
- **Chatbot conversacional com Google Gemini**: conhece todo o contexto em tempo real da bomba, sensor, Fitbit e álcool — com motor **offline determinístico** de reserva se não houver internet.
- **Modo Álcool**: botão rápido para registar consumo recente (janela de vigilância de 16h), baixando o limiar de alerta contra hipoglicemias tardias.

### 🏃 Modo Desporto & Fitbit (`Desporto`)
- Lê treinos, frequência cardíaca, FC em repouso, calorias ativas, passos e sono via **Google Health Connect**.
- Distingue **Treino em curso**, **Recuperação pós-treino (até 6h)** e **Sem treino**, além de controlo manual de sessão para quando o relógio só sincroniza no fim.

### 📈 Métricas Clínicas (`Métricas`)
- **Tempo no Alvo (TIR / TBR / TAR)** ponderado no tempo para **24 horas**, **7 dias** e **14 dias**, com cobertura de dados e cronómetro contínuo no alvo.
- **HbA1c estimada (GMI) sempre a 30 dias**: lê invariavelmente os últimos **30 dias** de histórico válido (persistência local de 31 dias + backfill automático do Health Connect), excluindo falhas de sensor.
- **Registos detalhados**: bólus recentes (manual, recomendado e autocorreção), hidratos/refeições, medições capilares do medidor (GS), desvio-padrão, CV% e Auto-Basal SmartGuard.

### 🎨 Experiência Pixel, Widget & Notificação Contínua
- **Arranque instantâneo em 2 fases**: abre de imediato com cache local e sincroniza CareLink/Health Connect em segundo plano com animações fluidas a 120 Hz.
- **Material You (Dynamic Color)** no Android 12+ com tema clássico **Espresso** de baixa fadiga visual e tipografia `Inter`.
- **Widget nativo Android** + **Notificação contínua silenciosa** com glicemia, seta, IOB, previsão validada a 30 min e alertas prioritários.

---

## 🏗️ Arquitetura do Projeto

```text
lib/
├── main.dart                         # Bootstrap paralelo instantâneo + WorkManager diferido
├── models/
│   └── pump_telemetry.dart           # Modelos SG, Bólus, Refeições, Medidor BG, SensorAlert, Suspensão
├── screens/
│   └── dashboard_screen.dart         # 5 separadores (Live, Desporto, Assistente, Métricas, Config)
├── services/
│   ├── carelink_service.dart         # OAuth2 auto-refresh (Auth0/MAG), parser v11/v13, xDrip+
│   ├── emergency_alert_service.dart  # Emergência SOS: deteção hipo grave, relatório IA, SMS & 112
│   ├── gemini_assistant_service.dart # Chatbot Gemini AI + deteção proativa de descida & hidratos
│   ├── health_connect_service.dart   # Escrita BG/Nutrição com filas retry + leitura Fitbit & 30d BG
│   ├── glucose_prediction_service.dart # Previsão 30 min conservadora + backtesting
│   ├── sport_prediction_service.dart # Avaliação de exercício e recuperação pós-treino
│   ├── time_in_range_service.dart    # TIR ponderado no tempo + streak contínuo
│   ├── telemetry_history_store.dart  # Persistência 30d (SG, Bólus, Refeições, BG, Álcool, Treino)
│   ├── notification_service.dart     # Bridge MethodChannel/EventChannel com Android nativo
│   ├── background_service.dart       # Sincronização periódica WorkManager (15 min)
│   └── widget_service.dart           # Sincronização com HomeWidget & notificação contínua
├── theme/
│   └── app_theme.dart                # Material You Dynamic Color + Espresso + Inter
└── widgets/
    ├── assistant_chat_tab.dart       # Interface do Chatbot + Modo Álcool + contexto em tempo real
    ├── emergency_sos_widgets.dart    # Modal de contagem SOS, configuração de contactos e 112
    ├── glucose_chart_card.dart       # Gráfico smooth com quebra de lacunas e marcadores
    ├── motion_widgets.dart           # Shimmer, ondas de loading, pulso live, transições 120 Hz
    ├── settings_modals.dart          # Modais CareLink/xDrip+, Intervalo-alvo e Chave Gemini
    └── tir_ring_painter.dart         # Anel TIR animado em CustomPainter

android/app/src/main/kotlin/com/minimed/bridge/minimed_pixel_bridge/
├── MainActivity.kt                   # Canais Flutter, permissões, file picker & BuildConfig bridge
├── MinimedNotificationListenerService.kt # Listener de notificações MiniMed Mobile (EU/US)
├── MinimedUiScraperService.kt        # AccessibilityService (SG, IOB, Bólus, Carbs, BG, Alertas)
├── MinimedRichNotificationService.kt # Notificação contínua silenciosa + alertas proativos de descida
└── MinimedWidgetProvider.kt          # AppWidgetProvider nativo Android
```

---

## 🚀 Configuração e Execução

### 1. Pré-requisitos
- Flutter SDK (`Dart ^3.13.5`)
- Android SDK (`compileSdk 36`, `minSdk 28`) & Java 17

### 2. Credenciais Locais (seguras e ignoradas pelo Git)
- **CareLink EU/US**: gera o `logindata.json` com `carelink_carepartner_api_login.py` e importa-o diretamente na app em **Config → CareLink / xDrip+**. Os tokens são guardados de forma cifrada no Android Keystore (`FlutterSecureStorage`) e renovam automaticamente.
- **Google Gemini API Key** (opcional para o Assistente AI — existe fallback local):
  - Podes inserir a chave diretamente na app (**Assistente → ícone 🔑** ou **Config → Assistente Gemini**), ou
  - Definir localmente em `android/local.properties` (ficheiro ignorado pelo Git):
    ```properties
    gemini.api.key=A_TUA_CHAVE_AQUI
    # Contactos de emergência pré-carregados opcionalmente (editáveis na app)
    emergency.mom.phone=+351XXXXXXXXX
    emergency.dad.phone=+351XXXXXXXXX
    ```

### 3. Executar e Testar
```bash
# Instalar dependências
flutter pub get

# Correr todos os testes Flutter (unitários e widgets)
flutter test

# Análise estática Dart
dart analyze lib test

# Testes unitários Kotlin (Android)
cd android && ./gradlew :app:testDebugUnitTest
```

---

## ⚠️ Aviso Clínico e de Segurança
> Esta aplicação é um projeto pessoal de apoio à visualização e análise de telemetria da **Medtronic MiniMed™ 780G**.
> - **Não é um dispositivo médico certificado** e não substitui os alertas oficiais da bomba nem as orientações do teu endocrinologista.
> - As previsões a 30 minutos e sugestões de hidratos do Assistente são **meramente orientativas**; confirma sempre com medição capilar (GS) em caso de sintomas ou falha do sensor.
> - Nunca commites `logindata.json`, keystores ou chaves API no repositório Git.
