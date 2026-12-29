

<p align="center">
  <img src="assets/icons/app_icon.png" width="180" alt="Logo WLP Music">
</p>

<p align="center">
  **WLP Music — Player de música para Android com visual retrô inspirado no Winamp de computador**
</p>
<p align="center">
  <img src="layout/layout.jpg" width="320" alt="WLP Music aberto no celular">
</p>

## Download

Acesse a página de releases para baixar a versão mais recente:

[**Baixar WLP Music**](https://github.com/washington-luis-pereira/wlp_music/releases)


Este pacote é a base inicial do projeto Flutter: identidade visual, tela inicial provisória, configuração do VS Code e script de build Android com incremento automático.

## 1. Pré-requisitos no Windows

- Flutter instalado e adicionado ao `PATH`.
- Android Studio instalado, com Android SDK e Platform-Tools.
- JDK 17 (o Android Studio também pode usar o JBR integrado).
- No VS Code, instale as extensões **Flutter** e **Dart**.

No terminal do VS Code, valide:

```powershell
flutter doctor -v
flutter doctor --android-licenses
```

Resolva os itens Android SDK/licenças indicados pelo `flutter doctor`.

## 2. Abrir e preparar

1. Extraia a pasta `wlp_music`.
2. Abra essa pasta no VS Code (`File > Open Folder`).
3. Se o Flutter não estiver em `C:\src\flutter`, ajuste `dart.flutterSdkPath` em `.vscode/settings.json` ou remova essa linha se `flutter` já estiver no PATH.
4. No terminal:

```powershell
flutter create --platforms=android .
flutter pub get
```

O comando `flutter create` cria os arquivos nativos Android que ainda não estão neste pacote. Depois, confira `android/app/build.gradle.kts` e mantenha `applicationId` como `com.wlp.music` (se o arquivo usar Groovy, ajuste `android/app/build.gradle`).

## 3. Gerar APK com versão automática

Use `Terminal > Run Build Task` e selecione **WLP Music: APK release (versão automática)**, ou execute:

```powershell
.\build_apk.ps1
```

O script incrementa `.build-number` a cada tentativa de build e gera um APK com nome versionado na raiz. Exemplo: `WLP-Music-v1.0.0-build2.apk`.

Para começar uma nova versão comercial, altere `version: 1.1.0+1` no `pubspec.yaml`. O número após `+` é a base caso `.build-number` ainda não exista; depois disso, o arquivo `.build-number` controla a sequência.

**Importante:** cada execução do script consome um número de build, mesmo se a compilação falhar depois do incremento. Faça commit do arquivo `.build-number` no Git para manter a sequência entre máquinas.

## 4. Identidade Android

- Nome exibido: `WLP Music`
- Application ID recomendado: `com.wlp.music`
- Ícone fonte: `assets/icons/app_icon.png` (512 × 512)

O `flutter_launcher_icons` gera os ícones Android durante o build.

## 5. Escopo desta primeira etapa

A tela Flutter incluída é apenas um esqueleto visual para validar a instalação e o pipeline de APK. Ainda não implementa leitura recursiva de pastas, reprodução em segundo plano, persistência de playlists, fila de prioridade, equalizador ou os comandos funcionais. Esses recursos serão implementados nas próximas etapas e testados em aparelho Android real.

---

<p align="center">
  Desenvolvido por **Washington Luis Pereira**
  <br>
  <a href="https://www.wlp.com.br">www.wlp.com.br</a>
</p>
## 🎬 Demonstração do WLP Music

Confira o WLP Music em funcionamento no Android:

https://github.com/user-attachments/assets/34f0812b-087b-4c6e-8032-d8dec435bd4f

