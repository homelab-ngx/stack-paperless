# Gotenberg 8.40.0, packaged from nixpkgs' pre-v9 recipe.
# Paperless-ngx 3.5.x uses gotenberg-client 1.2 against Gotenberg 8's API
# (/forms/pdfengines/merge and the 'pdfa' form field), which Gotenberg 9
# removed. Drop this package once Paperless-ngx supports Gotenberg 9.
{
  lib,
  buildGoModule,
  fetchFromGitHub,
  libreoffice-unwrapped,
  makeBinaryWrapper,
  makeWrapper,
  pdftk,
  qpdf,
  exiftool,
  pdfcpu,
  stdenvNoCC,
}:
let
  inherit (lib) getExe;
  jre' = libreoffice-unwrapped.jdk;

  unoconverter = stdenvNoCC.mkDerivation (finalAttrs: {
    pname = "unoconverter";
    version = "0.5.0";

    src = fetchFromGitHub {
      owner = "gotenberg";
      repo = "unoconverter";
      tag = "v${finalAttrs.version}";
      hash = "sha256-YxhZjsT/NkuzacQsWxLy5CkM2OMoBrLPR89Njy3Iexg=";
    };

    postPatch = ''
      substituteInPlace unoconv \
        --replace-fail "#!/usr/bin/env python" "#!${libreoffice-unwrapped.python.interpreter}"
    '';

    nativeBuildInputs = [ makeWrapper ];

    installPhase = ''
      runHook preInstall

      install -Dt $out/bin unoconv
      wrapProgram "$out/bin/unoconv" \
        --set-default UNO_PATH "${libreoffice-unwrapped}/lib/libreoffice/program/"

      runHook postInstall
    '';

    meta = {
      description = "Python script for interacting with LibreOffice";
      homepage = "https://github.com/gotenberg/unoconverter";
      license = lib.licenses.mit;
      mainProgram = "unoconv";
    };
  });
in
buildGoModule (finalAttrs: {
  pname = "gotenberg";
  version = "8.40.0";

  outputs = [
    "out"
    "hyphen"
  ];

  src = fetchFromGitHub {
    owner = "gotenberg";
    repo = "gotenberg";
    tag = "v${finalAttrs.version}";
    hash = "sha256-51ylEbKMcLiKP4xZGZ7Nnl9dKiH58VqEEbp7ieSEL58=";
  };

  vendorHash = "sha256-u31PCNvwFJagJWUZbaSVxHP4+K68jNMvW+hhAt9r0yQ=";

  nativeBuildInputs = [ makeBinaryWrapper ];

  ldflags = [
    "-s"
    "-w"
    "-X github.com/gotenberg/gotenberg/v8/cmd.Version=${finalAttrs.version}"
  ];

  # Upstream Go tests invoke Chromium and LibreOffice inside the Nix sandbox.
  doCheck = false;

  postInstall = ''
    mkdir $hyphen
    cp -r build/chromium-hyphen-data/*/* $hyphen/
  '';

  preFixup = ''
    wrapProgram $out/bin/gotenberg \
      --set CHROMIUM_HYPHEN_DATA_DIR_PATH "$hyphen" \
      --set EXIFTOOL_BIN_PATH "${getExe exiftool}" \
      --set JAVA_HOME "${jre'}" \
      --set PDFCPU_BIN_PATH "${getExe pdfcpu}" \
      --set PDFTK_BIN_PATH "${getExe pdftk}" \
      --set QPDF_BIN_PATH "${getExe qpdf}" \
      --set UNOCONVERTER_BIN_PATH "${getExe unoconverter}"
  '';

  meta = {
    description = "Converts numerous document formats into PDF files";
    mainProgram = "gotenberg";
    homepage = "https://gotenberg.dev";
    license = lib.licenses.mit;
  };
})
