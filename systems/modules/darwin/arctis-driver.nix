{
  lib,
  stdenv,
  darwinMinVersionHook,
  dotfilesPackageUpdaters,
  source,
}:
stdenv.mkDerivation {
  name = "arctis-audio-driver";
  src = source;
  buildInputs = [ (darwinMinVersionHook "15.0") ];
  patches = [ ./arctis-driver.patch ];
  postPatch = ''
    substituteInPlace proxyAudioDevice/ProxyAudioDevice.h \
      --replace-fail net.briankendall.ProxyAudioDevice dev.4evy.ArctisAudio \
      --replace-fail ProxyAudioBox_UID dev.4evy.ArctisBox \
      --replace-fail ProxyAudioDevice_UID dev.4evy.ArctisOutput \
      --replace-fail ProxyAudioDevice_ModelUID dev.4evy.ArctisModel \
      --replace-fail 'gDevice_SampleRate = 44100.0' 'gDevice_SampleRate = 48000.0'
    substituteInPlace proxyAudioDevice/Info.plist \
      --replace-fail '$(PRODUCT_BUNDLE_IDENTIFIER)' dev.4evy.ArctisAudio \
      --replace-fail '${"$"}{EXECUTABLE_NAME}' ArctisAudio \
      --replace-fail '${"$"}{PRODUCT_NAME}' ArctisAudio \
      --replace-fail '$(MARKETING_VERSION)' 1.0 \
      --replace-fail '$(CURRENT_PROJECT_VERSION)' 1 \
      --replace-fail BAFEF10F-7C8C-4207-944B-43A2A1DF2070 1713A83C-C81C-4810-AE83-8B513B133ED2
  '';
  buildPhase = ''
    runHook preBuild
    $CXX -std=c++17 -fblocks -O2 -DDEBUG=0 -bundle \
      -Ishared -IproxyAudioDevice -IproxyAudioDevice/PublicUtility \
      shared/AudioDevice.cpp proxyAudioDevice/*.cpp proxyAudioDevice/PublicUtility/*.cpp \
      -framework CoreAudio -framework CoreFoundation -framework IOKit -framework Carbon \
      -o ArctisAudio
    runHook postBuild
  '';
  installPhase = ''
    runHook preInstall
    bundle="$out/ArctisAudio.driver/Contents"
    install -Dm755 ArctisAudio "$bundle/MacOS/ArctisAudio"
    install -m644 proxyAudioDevice/Info.plist "$bundle/Info.plist"
    install -Dm644 proxyAudioDevice/DeviceIcon.icns "$bundle/Resources/DeviceIcon.icns"
    runHook postInstall
  '';
  dontStrip = true;
  passthru.updateScript = dotfilesPackageUpdaters.pins [ "source-proxy-audio-device" ];
  meta = {
    description = "Core Audio volume controls for the Arctis Nova Pro Wireless";
    homepage = "https://redirect.github.com/briankendall/proxy-audio-device";
    license = lib.licenses.unlicense;
    platforms = [ "aarch64-darwin" ];
  };
}
