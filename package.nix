{
  lib,
  stdenv,
  fetchurl,
  dpkg,
  autoPatchelfHook,
  wrapGAppsHook4,
  libadwaita,
  gtksourceview5,
  libzip,
  libnice,
  swift,
  adwaita-icon-theme,
  hicolor-icon-theme,
  libgee,
  atk,
  sqlite,
  glib-networking,
  libffi,
  openssl,
}:
stdenv.mkDerivation (finalAttrs: {
  pname = "luma";
  version = "5.1.0";

  src = fetchurl {
    url = "https://github.com/frida/luma/releases/download/${finalAttrs.version}/luma-${finalAttrs.version}-ubuntu-26.04-x86_64.deb";
    hash = "sha256-7i/nli4iGHfydAxao7EOt7HXrYm1SqlCk1vBg2mqYj0=";
  };

  nativeBuildInputs = [
    dpkg
    autoPatchelfHook
    wrapGAppsHook4
  ];

  buildInputs = [
    libadwaita
    gtksourceview5
    libzip
    libnice
    swift
    adwaita-icon-theme
    hicolor-icon-theme
    libgee
    atk
    sqlite
    glib-networking
    libffi
    openssl
  ];

  unpackPhase = "dpkg-deb -x $src .";

  installPhase = ''
    runHook preInstall
    mkdir -p $out
    cp -r usr/. $out/
    runHook postInstall
  '';

  meta = {
    description = "The official Frida GUI";
    homepage = "https://luma.frida.re/";
    license = lib.licenses.mit;
    platforms = [ "x86_64-linux" ];
    mainProgram = "luma";
  };
})