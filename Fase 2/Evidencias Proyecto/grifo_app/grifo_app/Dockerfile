# syntax=docker/dockerfile:1
# =====================================================================
# GrifoApp (Flutter Web) en Docker: compila la web y la sirve con nginx.
# Va en la carpeta del proyecto, junto a pubspec.yaml.
# =====================================================================

# ---------- 1) Compilación ----------
# Flutter se instala desde GitHub con la MISMA versión que usas en tu PC
# (flutter --version). Para otra versión: --build-arg FLUTTER_VERSION=3.50.2
FROM debian:bookworm-slim AS build
ARG FLUTTER_VERSION=3.50.0
RUN apt-get update \
 && apt-get install -y --no-install-recommends git curl unzip xz-utils ca-certificates \
 && rm -rf /var/lib/apt/lists/*
RUN git clone --depth 1 --branch ${FLUTTER_VERSION} https://github.com/flutter/flutter.git /flutter
ENV PATH="/flutter/bin:${PATH}"
RUN git config --global --add safe.directory /flutter \
 && flutter config --no-analytics --enable-web \
 && flutter precache --web \
 && flutter --version
WORKDIR /app

# Dependencias primero (se aprovecha la caché si pubspec no cambia)
COPY pubspec.yaml pubspec.lock ./
RUN flutter pub get

COPY . .

# Claves: NO están en el repositorio. Se reciben al construir (ver .env.example)
ARG SUPABASE_URL
ARG SUPABASE_ANON_KEY
ARG MAPS_API_KEY
ARG WEB_URL=http://localhost:8080

RUN test -n "$SUPABASE_URL" -a -n "$SUPABASE_ANON_KEY" -a -n "$MAPS_API_KEY" \
    || (echo "ERROR: faltan SUPABASE_URL, SUPABASE_ANON_KEY o MAPS_API_KEY (revisa tu archivo .env)" && exit 1)

# Genera los archivos de claves que Git ignora
RUN printf "class Env {\n  static const String supabaseUrl = '%s';\n  static const String supabaseAnonKey = '%s';\n  static const String mapsApiKey = '%s';\n}\n" \
      "$SUPABASE_URL" "$SUPABASE_ANON_KEY" "$MAPS_API_KEY" > lib/config/env.dart \
 && printf 'window.MAPS_API_KEY = "%s";\n' "$MAPS_API_KEY" > web/env.js \
 && sed -i "s|static const String webUrl = .*|static const String webUrl = '${WEB_URL}';|" lib/config/app_links.dart

RUN flutter build web --release

# ---------- 2) Servidor ----------
FROM nginx:alpine
COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY --from=build /app/build/web /usr/share/nginx/html
EXPOSE 80
HEALTHCHECK --interval=30s --timeout=3s CMD wget -qO- http://localhost/ >/dev/null || exit 1
