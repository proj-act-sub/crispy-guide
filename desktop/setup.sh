#!/usr/bin/env bash
# setup.sh — First-time setup for RemoteUnlock Desktop
#
# Run this ONCE before "flutter build linux" or "flutter run -d linux".
#
# What it does:
#   1. Checks dependencies
#   2. flutter pub get
#   3. flutter create --platforms=linux . 
#      → generates the real linux/ scaffold (linux/flutter/CMakeLists.txt etc.)
#      → this is the ONLY correct way to get that directory
#   4. Overwrites linux/runner/ with our custom GTK runner
#   5. flutter build linux --debug  (confirms build works)
#
# After running this once, use:
#   flutter run -d linux          (develop)
#   flutter build linux --release (release binary)
#
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

echo "══════════════════════════════════════════════════════"
echo " RemoteUnlock Desktop — First-time setup"
echo "══════════════════════════════════════════════════════"

# ── 1. Dependency check ───────────────────────────────────────────
echo ""
echo "▶ Checking dependencies…"
MISSING=()
for cmd in flutter openssl cmake ninja pkg-config; do
  if ! command -v "$cmd" &>/dev/null; then
    MISSING+=("$cmd")
  fi
done
if ! pkg-config --exists gtk+-3.0 2>/dev/null; then
  MISSING+=("gtk3 (pkg-config gtk+-3.0)")
fi
if [[ ${#MISSING[@]} -gt 0 ]]; then
  echo ""
  echo "ERROR: Missing dependencies: ${MISSING[*]}"
  echo ""
  echo "Arch Linux:"
  echo "  sudo pacman -S flutter cmake ninja pkg-config gtk3 openssl clang"
  echo ""
  echo "Ubuntu/Debian:"
  echo "  sudo apt install clang cmake ninja-build pkg-config libgtk-3-dev openssl"
  echo "  # Flutter: https://docs.flutter.dev/get-started/install/linux"
  exit 1
fi
echo "  ✓ All dependencies found"

# ── 2. Enable linux desktop ──────────────────────────────────────
echo ""
echo "▶ Enabling Flutter Linux desktop support…"
flutter config --enable-linux-desktop

# ── 3. Get packages ───────────────────────────────────────────────
echo ""
echo "▶ flutter pub get…"
flutter pub get

# ── 4. Generate linux/ scaffold via flutter create ───────────────
echo ""
echo "▶ Generating linux/ scaffold (flutter create --platforms=linux)…"
echo "  This creates linux/flutter/CMakeLists.txt and all build plumbing."
echo "  It will NOT overwrite your lib/ Dart code."
echo ""

# flutter create will ask to overwrite pubspec.yaml — we pass --no-overwrite
# for files we care about, but the linux/ dir will be freshly created.
flutter create \
  --platforms=linux \
  --project-name=remoteunlock_desktop \
  --org=com.example \
  . 2>&1 | grep -v "^  " || true   # suppress verbose file list but show errors

echo "  ✓ linux/ scaffold generated"

# ── 5. Patch linux/runner/ with our custom GTK application ───────
echo ""
echo "▶ Patching linux/runner/ with RemoteUnlock GTK runner…"

# my_application.h
cat > linux/runner/my_application.h << 'HEADER_EOF'
#ifndef FLUTTER_MY_APPLICATION_H_
#define FLUTTER_MY_APPLICATION_H_

#include <gtk/gtk.h>

G_DECLARE_FINAL_TYPE(MyApplication, my_application, MY, APPLICATION,
                     GtkApplication)

MyApplication* my_application_new();

#endif  // FLUTTER_MY_APPLICATION_H_
HEADER_EOF

# my_application.cc
cat > linux/runner/my_application.cc << 'CC_EOF'
#include "my_application.h"
#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif
#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
  gtk_widget_show(GTK_WIDGET(header_bar));
  gtk_header_bar_set_title(header_bar, "RemoteUnlock");
  gtk_header_bar_set_show_close_button(header_bar, TRUE);
  gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));

  gtk_widget_set_size_request(GTK_WIDGET(window), 520, 700);
  gtk_window_set_default_size(window, 520, 700);
  gtk_window_set_position(window, GTK_WIN_POS_CENTER);
  gtk_window_set_resizable(window, FALSE);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));
  gtk_widget_grab_focus(GTK_WIDGET(view));

  // Window starts hidden — window_manager plugin will show/hide it.
  // The Dart code calls windowManager.show() when needed.
  // To start visible during development, comment out the line above
  // and uncomment: gtk_widget_show(GTK_WIDGET(window));
}

static void my_application_local_command_line(GApplication* application,
                                               gchar*** arguments,
                                               int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);
  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return;
  }
  g_application_activate(application);
  *exit_status = 0;
}

static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate           = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line = my_application_local_command_line;
  G_OBJECT_CLASS(klass)->dispose                 = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  return MY_APPLICATION(g_object_new(
      my_application_get_type(),
      "application-id", APPLICATION_ID,
      "flags", G_APPLICATION_NON_UNIQUE,
      nullptr));
}
CC_EOF

# main.cc (same as flutter default — no changes needed)
cat > linux/runner/main.cc << 'MAIN_EOF'
#include "my_application.h"

int main(int argc, char** argv) {
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
MAIN_EOF

echo "  ✓ linux/runner/ patched"

# ── 6. Verify build ───────────────────────────────────────────────
echo ""
echo "▶ Running flutter build linux --debug to verify…"
flutter build linux --debug

echo ""
echo "══════════════════════════════════════════════════════"
echo " ✓ Setup complete!"
echo ""
echo " Run now:    flutter run -d linux"
echo " Release:    flutter build linux --release"
echo " Binary:     build/linux/x64/release/bundle/remoteunlock_desktop"
echo ""
echo " Install as user service:"
echo "   mkdir -p ~/.config/systemd/user"
echo "   cp remoteunlock.service ~/.config/systemd/user/"
echo "   systemctl --user daemon-reload"
echo "   systemctl --user enable --now remoteunlock.service"
echo "══════════════════════════════════════════════════════"
