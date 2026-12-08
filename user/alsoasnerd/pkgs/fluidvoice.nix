{
  appimageTools,
  fetchurl,
  lib,
}:
let
  pname = "fluidvoice";
  version = "0.0.19";

  # Upstream ships Linux only as a self-updating AppImage. This pins the
  # release instead, so the in-app updater has nothing it can replace: bump
  # `version` and `hash` together to move to a newer build.
  src = fetchurl {
    url = "https://github.com/altic-dev/FluidVoice-Desktop/releases/download/linux-v${version}/FluidVoice_${version}_linux_x64.AppImage";
    hash = "sha256-yUjlRvdO3Bjht/SJPHSgvvqwuTnv5ww0tIWVRTFV5/w=";
  };
in
appimageTools.wrapType2 {
  inherit pname version src;

  meta = {
    description = "On-device speech-to-text dictation";
    homepage = "https://github.com/altic-dev/FluidVoice-Desktop";
    license = lib.licenses.gpl3Only;
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    mainProgram = pname;
  };
}
