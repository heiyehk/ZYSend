#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#include <gio/gio.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include <string>
#include <unordered_map>

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  GtkWindow* main_window;
  FlMethodChannel* platform_channel;
  GDBusConnection* dbus_conn;
  guint dbus_action_sub_id;
  guint dbus_closed_sub_id;
  std::unordered_map<std::string, guint32>* logical_to_dbus;
  std::unordered_map<guint32, std::string>* dbus_to_logical;
  std::unordered_map<guint32, std::unordered_map<std::string, std::string>>*
      dbus_to_payload;
  FlValue* pending_action;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static std::string lookup_fl_string(FlValue* map,
                                    const char* key,
                                    const char* fallback) {
  if (map == nullptr || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) {
    return fallback;
  }
  FlValue* val = fl_value_lookup_string(map, key);
  if (val != nullptr && fl_value_get_type(val) == FL_VALUE_TYPE_STRING) {
    return fl_value_get_string(val);
  }
  return fallback;
}

static bool lookup_fl_bool(FlValue* map, const char* key, bool fallback) {
  if (map == nullptr || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) {
    return fallback;
  }
  FlValue* val = fl_value_lookup_string(map, key);
  if (val != nullptr && fl_value_get_type(val) == FL_VALUE_TYPE_BOOL) {
    return fl_value_get_bool(val);
  }
  return fallback;
}

static void dispatch_notification_action(
    MyApplication* self,
    const std::string& logical_id,
    const std::string& action_id,
    const std::unordered_map<std::string, std::string>& payload) {
  g_autoptr(FlValue) payload_map = fl_value_new_map();
  for (std::unordered_map<std::string, std::string>::const_iterator it =
           payload.begin();
       it != payload.end(); ++it) {
    fl_value_set_string_take(payload_map, it->first.c_str(),
                             fl_value_new_string(it->second.c_str()));
  }
  FlValue* event = fl_value_new_map();
  fl_value_set_string_take(event, "notificationId",
                           fl_value_new_string(logical_id.c_str()));
  fl_value_set_string_take(event, "actionId",
                           fl_value_new_string(action_id.c_str()));
  fl_value_set_string(event, "payload", payload_map);

  if (action_id == "open" && self->main_window != nullptr) {
    gtk_window_present(self->main_window);
  }

  if (self->platform_channel != nullptr) {
    fl_method_channel_invoke_method(self->platform_channel,
                                    "onNotificationAction", event, nullptr,
                                    nullptr, nullptr);
    fl_value_unref(event);
  } else {
    if (self->pending_action != nullptr) {
      fl_value_unref(self->pending_action);
    }
    self->pending_action = event;
  }
}

static void on_dbus_notification_action(GDBusConnection* /*connection*/,
                                        const gchar* /*sender_name*/,
                                        const gchar* /*object_path*/,
                                        const gchar* /*interface_name*/,
                                        const gchar* /*signal_name*/,
                                        GVariant* parameters,
                                        gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  guint32 dbus_id = 0;
  const gchar* raw_action = nullptr;
  g_variant_get(parameters, "(u&s)", &dbus_id, &raw_action);
  if (raw_action == nullptr || self->dbus_to_logical == nullptr) {
    return;
  }
  auto id_it = self->dbus_to_logical->find(dbus_id);
  if (id_it == self->dbus_to_logical->end()) {
    return;
  }
  std::string logical_id = id_it->second;
  std::unordered_map<std::string, std::string> payload;
  auto payload_it = self->dbus_to_payload->find(dbus_id);
  if (payload_it != self->dbus_to_payload->end()) {
    payload = payload_it->second;
  }
  std::string action_id =
      (g_strcmp0(raw_action, "default") == 0) ? "open" : raw_action;
  dispatch_notification_action(self, logical_id, action_id, payload);
}

static void on_dbus_notification_closed(GDBusConnection* /*connection*/,
                                        const gchar* /*sender_name*/,
                                        const gchar* /*object_path*/,
                                        const gchar* /*interface_name*/,
                                        const gchar* /*signal_name*/,
                                        GVariant* parameters,
                                        gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  guint32 dbus_id = 0;
  guint32 reason = 0;
  g_variant_get(parameters, "(uu)", &dbus_id, &reason);
  if (self->dbus_to_logical == nullptr) {
    return;
  }
  auto id_it = self->dbus_to_logical->find(dbus_id);
  if (id_it != self->dbus_to_logical->end()) {
    self->logical_to_dbus->erase(id_it->second);
    self->dbus_to_logical->erase(id_it);
  }
  self->dbus_to_payload->erase(dbus_id);
}

static bool ensure_dbus_notifications(MyApplication* self) {
  if (self->dbus_conn != nullptr) {
    return true;
  }
  g_autoptr(GError) error = nullptr;
  self->dbus_conn = g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, &error);
  if (self->dbus_conn == nullptr) {
    return false;
  }
  self->dbus_action_sub_id = g_dbus_connection_signal_subscribe(
      self->dbus_conn, "org.freedesktop.Notifications",
      "org.freedesktop.Notifications", "ActionInvoked",
      "/org/freedesktop/Notifications", nullptr, G_DBUS_SIGNAL_FLAGS_NONE,
      on_dbus_notification_action, self, nullptr);
  self->dbus_closed_sub_id = g_dbus_connection_signal_subscribe(
      self->dbus_conn, "org.freedesktop.Notifications",
      "org.freedesktop.Notifications", "NotificationClosed",
      "/org/freedesktop/Notifications", nullptr, G_DBUS_SIGNAL_FLAGS_NONE,
      on_dbus_notification_closed, self, nullptr);
  return true;
}

static bool show_linux_notification(MyApplication* self, FlValue* args) {
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    return false;
  }
  if (!ensure_dbus_notifications(self)) {
    return false;
  }
  std::string logical_id = lookup_fl_string(args, "id", "");
  if (logical_id.empty()) {
    return false;
  }
  std::string category = lookup_fl_string(args, "category", "chat_message");
  std::string title = lookup_fl_string(args, "title", "ZYSend");
  std::string body = lookup_fl_string(args, "body", "");
  std::string sub_text = lookup_fl_string(args, "subText", "");
  if (!sub_text.empty()) {
    if (!body.empty()) {
      body += "\n";
    }
    body += sub_text;
  }
  bool ongoing = lookup_fl_bool(args, "ongoing", false);

  guint32 replaces_id = 0;
  auto existing = self->logical_to_dbus->find(logical_id);
  if (existing != self->logical_to_dbus->end()) {
    replaces_id = existing->second;
  }

  GVariantBuilder actions_builder;
  g_variant_builder_init(&actions_builder, G_VARIANT_TYPE("as"));
  g_variant_builder_add(&actions_builder, "s", "default");
  g_variant_builder_add(&actions_builder, "s", "Open");

  FlValue* raw_actions = fl_value_lookup_string(args, "actions");
  if (raw_actions != nullptr &&
      fl_value_get_type(raw_actions) == FL_VALUE_TYPE_LIST) {
    size_t count = fl_value_get_length(raw_actions);
    for (size_t i = 0; i < count; ++i) {
      FlValue* item = fl_value_get_list_value(raw_actions, i);
      std::string act_id = lookup_fl_string(item, "id", "");
      std::string label = lookup_fl_string(item, "label", "");
      if (!act_id.empty() && !label.empty()) {
        g_variant_builder_add(&actions_builder, "s", act_id.c_str());
        g_variant_builder_add(&actions_builder, "s", label.c_str());
      }
    }
  }

  GVariantBuilder hints_builder;
  g_variant_builder_init(&hints_builder, G_VARIANT_TYPE("a{sv}"));
  guchar urgency = 1;
  if (category == "incoming_request") {
    urgency = 2;
  } else if (category == "transfer_progress") {
    urgency = 0;
  }
  g_variant_builder_add(&hints_builder, "{sv}", "urgency",
                        g_variant_new_byte(urgency));
  if (ongoing) {
    g_variant_builder_add(&hints_builder, "{sv}", "resident",
                          g_variant_new_boolean(TRUE));
  }
  FlValue* progress_val = fl_value_lookup_string(args, "progress");
  if (progress_val != nullptr &&
      fl_value_get_type(progress_val) == FL_VALUE_TYPE_INT) {
    int64_t pct = fl_value_get_int(progress_val);
    if (pct >= 0) {
      if (pct > 100) {
        pct = 100;
      }
      g_variant_builder_add(&hints_builder, "{sv}", "value",
                            g_variant_new_int32(static_cast<gint32>(pct)));
    }
  }

  gint32 timeout_ms = ongoing ? 0 : -1;
  g_autoptr(GError) error = nullptr;
  g_autoptr(GVariant) reply = g_dbus_connection_call_sync(
      self->dbus_conn, "org.freedesktop.Notifications",
      "/org/freedesktop/Notifications", "org.freedesktop.Notifications",
      "Notify",
      g_variant_new("(susssasa{sv}i)", "ZYSend", replaces_id, "zysend",
                    title.c_str(), body.c_str(), &actions_builder,
                    &hints_builder, timeout_ms),
      G_VARIANT_TYPE("(u)"), G_DBUS_CALL_FLAGS_NONE, 2000, nullptr, &error);
  if (reply == nullptr) {
    return false;
  }

  guint32 dbus_id = 0;
  g_variant_get(reply, "(u)", &dbus_id);
  if (dbus_id == 0) {
    return false;
  }

  std::unordered_map<std::string, std::string> payload;
  FlValue* raw_payload = fl_value_lookup_string(args, "payload");
  if (raw_payload != nullptr &&
      fl_value_get_type(raw_payload) == FL_VALUE_TYPE_MAP) {
    size_t count = fl_value_get_length(raw_payload);
    for (size_t i = 0; i < count; ++i) {
      FlValue* k = fl_value_get_map_key(raw_payload, i);
      FlValue* v = fl_value_get_map_value(raw_payload, i);
      if (k != nullptr && v != nullptr &&
          fl_value_get_type(k) == FL_VALUE_TYPE_STRING &&
          fl_value_get_type(v) == FL_VALUE_TYPE_STRING) {
        payload[fl_value_get_string(k)] = fl_value_get_string(v);
      }
    }
  }

  (*self->logical_to_dbus)[logical_id] = dbus_id;
  (*self->dbus_to_logical)[dbus_id] = logical_id;
  (*self->dbus_to_payload)[dbus_id] = payload;
  return true;
}

static void cancel_linux_notification(MyApplication* self,
                                      const std::string& logical_id) {
  if (self->logical_to_dbus == nullptr) {
    return;
  }
  auto it = self->logical_to_dbus->find(logical_id);
  if (it == self->logical_to_dbus->end()) {
    return;
  }
  guint32 dbus_id = it->second;
  self->logical_to_dbus->erase(it);
  self->dbus_to_logical->erase(dbus_id);
  self->dbus_to_payload->erase(dbus_id);
  if (self->dbus_conn != nullptr) {
    g_dbus_connection_call(
        self->dbus_conn, "org.freedesktop.Notifications",
        "/org/freedesktop/Notifications", "org.freedesktop.Notifications",
        "CloseNotification", g_variant_new("(u)", dbus_id), nullptr,
        G_DBUS_CALL_FLAGS_NONE, -1, nullptr, nullptr, nullptr);
  }
}

static void method_call_cb(FlMethodChannel* /*channel*/,
                           FlMethodCall* method_call,
                           gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  FlValue* args = fl_method_call_get_args(method_call);
  g_autoptr(FlMethodResponse) response = nullptr;

  if (g_strcmp0(method, "getDeviceInfo") == 0) {
    g_autoptr(FlValue) map = fl_value_new_map();
    const gchar* host = g_get_host_name();
    fl_value_set_string_take(map, "deviceName",
                             fl_value_new_string(host ? host : "Linux"));
    fl_value_set_string_take(map, "deviceModel", fl_value_new_string("Linux"));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(map));
  } else if (g_strcmp0(method, "requestNotificationPermission") == 0) {
    bool ok = ensure_dbus_notifications(self);
    g_autoptr(FlValue) res = fl_value_new_bool(ok ? TRUE : FALSE);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(res));
  } else if (g_strcmp0(method, "consumePendingNotificationAction") == 0) {
    FlValue* pending = self->pending_action;
    self->pending_action = nullptr;
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(pending));
    if (pending != nullptr) {
      fl_value_unref(pending);
    }
  } else if (g_strcmp0(method, "showNotification") == 0) {
    bool ok = show_linux_notification(self, args);
    g_autoptr(FlValue) res = fl_value_new_bool(ok ? TRUE : FALSE);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(res));
  } else if (g_strcmp0(method, "cancelNotification") == 0) {
    std::string id = lookup_fl_string(args, "id", "");
    if (!id.empty()) {
      cancel_linux_notification(self, id);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "updateTaskbarProgress") == 0) {
    g_autoptr(FlValue) res = fl_value_new_bool(TRUE);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(res));
  } else if (g_strcmp0(method, "bringToFront") == 0) {
    if (self->main_window != nullptr) {
      gtk_window_present(self->main_window);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }

  fl_method_call_respond(method_call, response, nullptr);
}

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* /*self*/, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  self->main_window = window;

  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland assume the header bar will work (may need changing
  // if future cases occur).
  gboolean use_header_bar = TRUE;
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
    }
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "ZYSend");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "ZYSend");
  }

  gtk_window_set_default_size(window, 920, 640);
  GdkGeometry geom{};
  geom.min_width = 420;
  geom.min_height = 520;
  gtk_window_set_geometry_hints(window, nullptr, &geom, GDK_HINT_MIN_SIZE);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->platform_channel = fl_method_channel_new(
      fl_engine_get_messenger(fl_view_get_engine(view)),
      "io.github.heiyehk.zysend/platform", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->platform_channel,
                                            method_call_cb, self, nullptr);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  if (self->dbus_conn != nullptr) {
    if (self->dbus_action_sub_id != 0) {
      g_dbus_connection_signal_unsubscribe(self->dbus_conn,
                                           self->dbus_action_sub_id);
      self->dbus_action_sub_id = 0;
    }
    if (self->dbus_closed_sub_id != 0) {
      g_dbus_connection_signal_unsubscribe(self->dbus_conn,
                                           self->dbus_closed_sub_id);
      self->dbus_closed_sub_id = 0;
    }
    g_clear_object(&self->dbus_conn);
  }
  g_clear_object(&self->platform_channel);
  if (self->pending_action != nullptr) {
    fl_value_unref(self->pending_action);
    self->pending_action = nullptr;
  }
  delete self->logical_to_dbus;
  self->logical_to_dbus = nullptr;
  delete self->dbus_to_logical;
  self->dbus_to_logical = nullptr;
  delete self->dbus_to_payload;
  self->dbus_to_payload = nullptr;
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {
  self->main_window = nullptr;
  self->platform_channel = nullptr;
  self->dbus_conn = nullptr;
  self->dbus_action_sub_id = 0;
  self->dbus_closed_sub_id = 0;
  self->logical_to_dbus = new std::unordered_map<std::string, guint32>();
  self->dbus_to_logical = new std::unordered_map<guint32, std::string>();
  self->dbus_to_payload =
      new std::unordered_map<guint32,
                             std::unordered_map<std::string, std::string>>();
  self->pending_action = nullptr;
}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
