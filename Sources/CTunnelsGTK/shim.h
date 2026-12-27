// GTK, libadwaita, VTE and libsecret for the Linux window. GTK's cast
// macros don't reach Swift, so the few calls the window makes on a widget
// of a certain kind are here, and every widget is a GtkWidget * outside.
#ifndef TUNNELS_GTK_SHIM_H
#define TUNNELS_GTK_SHIM_H

#include <adwaita.h>
#include <vte/vte.h>
#include <libsecret/secret.h>
#include <pty.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>
#include <math.h>
#include <glib-unix.h>

typedef GtkWidget TW;

// MARK: Objects and signals

static inline void tg_connect(gpointer o, const char *signal, GCallback cb, gpointer data, GClosureNotify gone) {
    g_signal_connect_data(o, signal, cb, data, gone, (GConnectFlags)0);
}
static inline void tg_idle(GSourceFunc f, gpointer data, GDestroyNotify gone) { g_idle_add_full(G_PRIORITY_DEFAULT, f, data, gone); }
static inline guint tg_timeout(guint ms, GSourceFunc f, gpointer data, GDestroyNotify gone) {
    return g_timeout_add_full(G_PRIORITY_DEFAULT, ms, f, data, gone);
}
static inline gboolean tg_get_bool(gpointer o, const char *name) { gboolean v = FALSE; g_object_get(o, name, &v, NULL); return v; }
static inline void tg_set_bool(gpointer o, const char *name, gboolean v) { g_object_set(o, name, v, NULL); }

// MARK: Containers

static inline void tg_append(TW *box, TW *child) { gtk_box_append(GTK_BOX(box), child); }
static inline void tg_clear(TW *box) { TW *c; while ((c = gtk_widget_get_first_child(box))) gtk_box_remove(GTK_BOX(box), c); }
static inline GtkBox *tg_box(TW *b) { return GTK_BOX(b); }
static inline void tg_remove(TW *box, TW *child) { gtk_box_remove(GTK_BOX(box), child); }
static inline TW *tg_scroll(TW *child, gboolean across) {
    TW *s = gtk_scrolled_window_new();
    gtk_scrolled_window_set_policy(GTK_SCROLLED_WINDOW(s), across ? GTK_POLICY_AUTOMATIC : GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC);
    gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(s), child);
    return s;
}
static inline void tg_scroll_natural(TW *s, int most) {
    gtk_scrolled_window_set_propagate_natural_height(GTK_SCROLLED_WINDOW(s), TRUE);
    gtk_scrolled_window_set_max_content_height(GTK_SCROLLED_WINDOW(s), most);
}
static inline double tg_scroll_value(TW *s) { return gtk_adjustment_get_value(gtk_scrolled_window_get_vadjustment(GTK_SCROLLED_WINDOW(s))); }
static inline void tg_scroll_to(TW *s, double v) { gtk_adjustment_set_value(gtk_scrolled_window_get_vadjustment(GTK_SCROLLED_WINDOW(s)), v); }
static inline TW *tg_overlay(TW *child) { TW *o = gtk_overlay_new(); gtk_overlay_set_child(GTK_OVERLAY(o), child); return o; }
static inline void tg_overlay_add(TW *o, TW *w) { gtk_overlay_add_overlay(GTK_OVERLAY(o), w); }
static inline void tg_overlay_remove(TW *o, TW *w) { gtk_overlay_remove_overlay(GTK_OVERLAY(o), w); }
static inline TW *tg_flow(int gap) {
    TW *f = gtk_flow_box_new();
    gtk_flow_box_set_selection_mode(GTK_FLOW_BOX(f), GTK_SELECTION_NONE);
    gtk_flow_box_set_row_spacing(GTK_FLOW_BOX(f), gap);
    gtk_flow_box_set_column_spacing(GTK_FLOW_BOX(f), gap);
    gtk_flow_box_set_max_children_per_line(GTK_FLOW_BOX(f), 12);
    return f;
}
static inline void tg_flow_columns(TW *f, int least, int most) {
    gtk_flow_box_set_homogeneous(GTK_FLOW_BOX(f), TRUE);
    gtk_flow_box_set_min_children_per_line(GTK_FLOW_BOX(f), least);
    gtk_flow_box_set_max_children_per_line(GTK_FLOW_BOX(f), most);
}
static inline void tg_flow_add(TW *f, TW *w) { gtk_flow_box_append(GTK_FLOW_BOX(f), w); }
static inline TW *tg_fixed(void) { return gtk_fixed_new(); }
static inline void tg_fixed_put(TW *f, TW *w, double x, double y) { gtk_fixed_put(GTK_FIXED(f), w, x, y); }
static inline void tg_fixed_move(TW *f, TW *w, double x, double y) { gtk_fixed_move(GTK_FIXED(f), w, x, y); }
static inline void tg_fixed_remove(TW *f, TW *w) { gtk_fixed_remove(GTK_FIXED(f), w); }

// MARK: Labels

static inline TW *tg_label(const char *s) {
    TW *l = gtk_label_new(s);
    gtk_label_set_xalign(GTK_LABEL(l), 0);
    return l;
}
static inline void tg_label_set(TW *l, const char *s) { gtk_label_set_text(GTK_LABEL(l), s); }
static inline void tg_label_ellipsis(TW *l, gboolean middle) { gtk_label_set_ellipsize(GTK_LABEL(l), middle ? PANGO_ELLIPSIZE_MIDDLE : PANGO_ELLIPSIZE_END); }
/// Labels in `w` take the room they are given, not what their words want.
static inline void tg_label_narrow(TW *w) {
    if (GTK_IS_LABEL(w)) { gtk_label_set_max_width_chars(GTK_LABEL(w), 1); gtk_widget_set_hexpand(w, TRUE); return; }
    for (TW *c = gtk_widget_get_first_child(w); c; c = gtk_widget_get_next_sibling(c)) if (!gtk_widget_has_css_class(c, "tag")) tg_label_narrow(c);
}
/// Scrolls just enough to show `w`.
static inline void tg_scroll_into(TW *s, TW *w) {
    GtkAdjustment *a = gtk_scrolled_window_get_vadjustment(GTK_SCROLLED_WINDOW(s));
    graphene_rect_t r;
    if (!gtk_widget_compute_bounds(w, gtk_widget_get_parent(w), &r)) return;
    double top = r.origin.y - 24, end = r.origin.y + r.size.height + 12, at = gtk_adjustment_get_value(a), page = gtk_adjustment_get_page_size(a);
    if (top < at) gtk_adjustment_set_value(a, top); else if (end > at + page) gtk_adjustment_set_value(a, end - page);
}
/// A row of what `s` scrolls, at its top.
static inline void tg_scroll_top(TW *s, TW *w) {
    graphene_rect_t r;
    if (gtk_widget_compute_bounds(w, gtk_widget_get_parent(w), &r)) tg_scroll_to(s, r.origin.y);
}
static inline void tg_label_ellipsis_off(TW *l) { gtk_label_set_ellipsize(GTK_LABEL(l), PANGO_ELLIPSIZE_NONE); }
static inline void tg_label_wrap(TW *l, int most) {
    gtk_label_set_wrap(GTK_LABEL(l), TRUE);
    gtk_label_set_wrap_mode(GTK_LABEL(l), PANGO_WRAP_WORD_CHAR);
    if (most > 0) gtk_label_set_max_width_chars(GTK_LABEL(l), most);
}
static inline void tg_label_center(TW *l) { gtk_label_set_justify(GTK_LABEL(l), GTK_JUSTIFY_CENTER); gtk_label_set_xalign(GTK_LABEL(l), 0.5); }
static inline void tg_label_selectable(TW *l) { gtk_label_set_selectable(GTK_LABEL(l), TRUE); gtk_widget_set_focusable(l, FALSE); }
static inline void tg_label_chars(TW *l, int n) { gtk_label_set_width_chars(GTK_LABEL(l), n); }

// MARK: Controls

static inline TW *tg_button(TW *child) { TW *b = gtk_button_new(); gtk_button_set_child(GTK_BUTTON(b), child); return b; }
static inline void tg_button_child(TW *b, TW *child) { gtk_button_set_child(GTK_BUTTON(b), child); }
static inline TW *tg_switch(gboolean on) { TW *s = gtk_switch_new(); gtk_switch_set_active(GTK_SWITCH(s), on); gtk_widget_set_valign(s, GTK_ALIGN_CENTER); return s; }
static inline gboolean tg_switch_on(TW *s) { return gtk_switch_get_active(GTK_SWITCH(s)); }
static inline void tg_switch_set(TW *s, gboolean on) { gtk_switch_set_active(GTK_SWITCH(s), on); }
static inline TW *tg_check(const char *label, gboolean on) {
    TW *c = label ? gtk_check_button_new_with_label(label) : gtk_check_button_new();
    gtk_check_button_set_active(GTK_CHECK_BUTTON(c), on);
    return c;
}
static inline gboolean tg_check_on(TW *c) { return gtk_check_button_get_active(GTK_CHECK_BUTTON(c)); }
static inline void tg_check_set(TW *c, gboolean on) { gtk_check_button_set_active(GTK_CHECK_BUTTON(c), on); }
static inline TW *tg_entry(const char *text, const char *hint) {
    TW *e = gtk_entry_new();
    gtk_editable_set_text(GTK_EDITABLE(e), text);
    if (hint && *hint) gtk_entry_set_placeholder_text(GTK_ENTRY(e), hint);
    return e;
}
/// The keyboard to a widget; in a field, after its words and not over them.
static inline void tg_focus_on(TW *w) { gtk_widget_grab_focus(w); if (GTK_IS_EDITABLE(w)) gtk_editable_set_position(GTK_EDITABLE(w), -1); }
static inline TW *tg_password_entry(void) { TW *e = gtk_password_entry_new(); gtk_password_entry_set_show_peek_icon(GTK_PASSWORD_ENTRY(e), TRUE); return e; }
static inline const char *tg_text(TW *e) { return gtk_editable_get_text(GTK_EDITABLE(e)); }
static inline void tg_text_set(TW *e, const char *s) { gtk_editable_set_text(GTK_EDITABLE(e), s); gtk_editable_set_position(GTK_EDITABLE(e), -1); }
static inline void tg_text_width(TW *e, int chars) { gtk_editable_set_width_chars(GTK_EDITABLE(e), chars); gtk_editable_set_max_width_chars(GTK_EDITABLE(e), chars); }
static inline TW *tg_text_view(const char *s, gboolean editable) {
    TW *v = gtk_text_view_new();
    gtk_text_view_set_wrap_mode(GTK_TEXT_VIEW(v), GTK_WRAP_WORD_CHAR);
    gtk_text_view_set_editable(GTK_TEXT_VIEW(v), editable);
    gtk_text_view_set_cursor_visible(GTK_TEXT_VIEW(v), editable);
    gtk_text_view_set_accepts_tab(GTK_TEXT_VIEW(v), FALSE);
    gtk_text_buffer_set_text(gtk_text_view_get_buffer(GTK_TEXT_VIEW(v)), s, -1);
    return v;
}
static inline gpointer tg_text_buffer(TW *v) { return gtk_text_view_get_buffer(GTK_TEXT_VIEW(v)); }
static inline char *tg_text_view_text(TW *v) {
    GtkTextIter a, b; GtkTextBuffer *t = gtk_text_view_get_buffer(GTK_TEXT_VIEW(v));
    gtk_text_buffer_get_bounds(t, &a, &b);
    return gtk_text_buffer_get_text(t, &a, &b, FALSE);
}
static inline void tg_text_view_set(TW *v, const char *s) { gtk_text_buffer_set_text(gtk_text_view_get_buffer(GTK_TEXT_VIEW(v)), s, -1); }
static inline TW *tg_dropdown(const char *const *names, guint at) {
    TW *d = gtk_drop_down_new_from_strings(names);
    gtk_drop_down_set_selected(GTK_DROP_DOWN(d), at);
    return d;
}
static inline guint tg_dropdown_at(TW *d) { return gtk_drop_down_get_selected(GTK_DROP_DOWN(d)); }
static inline void tg_dropdown_search(TW *d) {
    gtk_drop_down_set_expression(GTK_DROP_DOWN(d), gtk_property_expression_new(GTK_TYPE_STRING_OBJECT, NULL, "string"));
    gtk_drop_down_set_enable_search(GTK_DROP_DOWN(d), TRUE);
}

// MARK: Popovers

static inline TW *tg_popover(TW *parent, TW *child) {
    TW *p = gtk_popover_new();
    gtk_popover_set_child(GTK_POPOVER(p), child);
    gtk_popover_set_has_arrow(GTK_POPOVER(p), FALSE);
    gtk_widget_set_parent(p, parent);
    return p;
}
static inline void tg_popover_at(TW *p, double x, double y) { GdkRectangle r = { (int)x, (int)y, 1, 1 }; gtk_popover_set_pointing_to(GTK_POPOVER(p), &r); }
static inline void tg_popover_below(TW *p) { gtk_popover_set_position(GTK_POPOVER(p), GTK_POS_BOTTOM); }
static inline void tg_popover_right(TW *p) { gtk_popover_set_position(GTK_POPOVER(p), GTK_POS_RIGHT); }
static inline void tg_popover_open(TW *p) { gtk_popover_popup(GTK_POPOVER(p)); }
static inline void tg_popover_close(TW *p) { gtk_popover_popdown(GTK_POPOVER(p)); }

// MARK: Windows

static inline TW *tg_window(GtkApplication *app, const char *title, int w, int h) {
    TW *win = adw_application_window_new(app);
    gtk_window_set_title(GTK_WINDOW(win), title);
    gtk_window_set_default_size(GTK_WINDOW(win), w, h);
    return win;
}
static inline void tg_window_content(TW *w, TW *c) { adw_application_window_set_content(ADW_APPLICATION_WINDOW(w), c); }
static inline void tg_window_title(TW *w, const char *t) { gtk_window_set_title(GTK_WINDOW(w), t); }
static inline void tg_window_over(TW *w, TW *parent, gboolean modal) {
    gtk_window_set_transient_for(GTK_WINDOW(w), GTK_WINDOW(parent));
    gtk_window_set_modal(GTK_WINDOW(w), modal);
    gtk_window_set_destroy_with_parent(GTK_WINDOW(w), TRUE);
}
static inline void tg_window_fixed(TW *w) { gtk_window_set_resizable(GTK_WINDOW(w), FALSE); }
static inline void tg_present(TW *w) { gtk_window_present(GTK_WINDOW(w)); }
static inline void tg_window_close(TW *w) { gtk_window_close(GTK_WINDOW(w)); }
static inline void tg_window_destroy(TW *w) { gtk_window_destroy(GTK_WINDOW(w)); }
static inline void tg_window_minimize(TW *w) { gtk_window_minimize(GTK_WINDOW(w)); }
static inline void tg_window_maximize(TW *w) { if (gtk_window_is_maximized(GTK_WINDOW(w))) gtk_window_unmaximize(GTK_WINDOW(w)); else gtk_window_maximize(GTK_WINDOW(w)); }
static inline gboolean tg_window_active(TW *w) { return gtk_window_is_active(GTK_WINDOW(w)); }
static inline void tg_window_size(TW *w, int *a, int *b) { gtk_window_get_default_size(GTK_WINDOW(w), a, b); }
static inline TW *tg_window_focus(TW *w) { return gtk_window_get_focus(GTK_WINDOW(w)); }
static inline void tg_window_default(TW *w, TW *b) { gtk_window_set_default_widget(GTK_WINDOW(w), b); }
static inline TW *tg_window_controls(gboolean end) { return gtk_window_controls_new(end ? GTK_PACK_END : GTK_PACK_START); }
static inline TW *tg_handle(TW *child) { TW *h = gtk_window_handle_new(); gtk_window_handle_set_child(GTK_WINDOW_HANDLE(h), child); return h; }
static inline TW *tg_root(TW *w) { GtkRoot *r = gtk_widget_get_root(w); return r ? GTK_WIDGET(r) : NULL; }

/// A layout for windows at most `width` wide. Of several, the last one that
/// fits is on. Its signals are "apply" and "unapply".
static inline gpointer tg_breakpoint(TW *w, int width) {
    AdwBreakpoint *b = adw_breakpoint_new(adw_breakpoint_condition_new_length(ADW_BREAKPOINT_CONDITION_MAX_WIDTH, width, ADW_LENGTH_UNIT_PX));
    adw_application_window_add_breakpoint(ADW_APPLICATION_WINDOW(w), b);
    return b;
}
/// A dialog inside the window: Escape closes it, and keys stay in it.
static inline TW *tg_dialog(const char *title, TW *child, int width, int height) {
    AdwDialog *d = adw_dialog_new();
    adw_dialog_set_title(d, title);
    adw_dialog_set_child(d, child);
    adw_dialog_set_content_width(d, width);
    if (height > 0) adw_dialog_set_content_height(d, height);
    return GTK_WIDGET(d);
}
static inline void tg_dialog_open(TW *d, TW *over) { adw_dialog_present(ADW_DIALOG(d), over); }
static inline void tg_dialog_height(TW *d, int h) { adw_dialog_set_content_height(ADW_DIALOG(d), h); }
static inline void tg_dialog_close(TW *d) { adw_dialog_force_close(ADW_DIALOG(d)); }
static inline void tg_dialog_focus(TW *d, TW *w) { adw_dialog_set_focus(ADW_DIALOG(d), w); }
static inline void tg_dialog_default(TW *d, TW *w) { adw_dialog_set_default_widget(ADW_DIALOG(d), w); }
static inline void tg_enter_presses_default(TW *entry) { gtk_entry_set_activates_default(GTK_ENTRY(entry), TRUE); }

/// The widget called `name` (see gtk_widget_set_name) inside `w`.
static inline TW *tg_find(TW *w, const char *name) {
    if (g_strcmp0(gtk_widget_get_name(w), name) == 0) return w;
    for (TW *c = gtk_widget_get_first_child(w); c; c = gtk_widget_get_next_sibling(c)) { TW *f = tg_find(c, name); if (f) return f; }
    return NULL;
}

// MARK: Keys, pointer, drag and drop

static inline gpointer tg_keys(TW *w, gboolean first) {
    GtkEventController *c = gtk_event_controller_key_new();
    if (first) gtk_event_controller_set_propagation_phase(c, GTK_PHASE_CAPTURE);
    gtk_widget_add_controller(w, c);
    return c;
}
static inline gpointer tg_click(TW *w, guint button, gboolean first) {
    GtkGesture *g = gtk_gesture_click_new();
    gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(g), button);
    if (first) gtk_event_controller_set_propagation_phase(GTK_EVENT_CONTROLLER(g), GTK_PHASE_CAPTURE);
    gtk_widget_add_controller(w, GTK_EVENT_CONTROLLER(g));
    return g;
}
static inline guint tg_event_state(gpointer controller) { return gtk_event_controller_get_current_event_state(GTK_EVENT_CONTROLLER(controller)); }
static inline gpointer tg_focus(TW *w) { GtkEventController *c = gtk_event_controller_focus_new(); gtk_widget_add_controller(w, c); return c; }
static inline gpointer tg_motion(TW *w) { GtkEventController *c = gtk_event_controller_motion_new(); gtk_widget_add_controller(w, c); return c; }
static inline gpointer tg_drag_gesture(TW *w) { GtkGesture *g = gtk_gesture_drag_new(); gtk_widget_add_controller(w, GTK_EVENT_CONTROLLER(g)); return g; }
/// What is dragged looks like the thing itself, not like the text it carries.
static inline void tg_drag_begin(GtkDragSource *d, GdkDrag *drag, gpointer w) {
    (void)drag;
    GdkPaintable *p = gtk_widget_paintable_new(GTK_WIDGET(w));
    GdkPaintable *now = gdk_paintable_get_current_image(p);
    gtk_drag_source_set_icon(d, now, 12, 12);
    g_object_unref(now); g_object_unref(p);
}
static inline void tg_drag_text(TW *w, const char *text) {
    GtkDragSource *d = gtk_drag_source_new();
    GdkContentProvider *p = gdk_content_provider_new_typed(G_TYPE_STRING, text);
    gtk_drag_source_set_content(d, p);
    gtk_drag_source_set_actions(d, GDK_ACTION_MOVE);
    g_signal_connect(d, "drag-begin", G_CALLBACK(tg_drag_begin), w);
    g_object_unref(p);
    gtk_widget_add_controller(w, GTK_EVENT_CONTROLLER(d));
}
static inline gpointer tg_drop_text(TW *w) {
    GtkDropTarget *t = gtk_drop_target_new(G_TYPE_STRING, GDK_ACTION_MOVE);
    gtk_event_controller_set_propagation_phase(GTK_EVENT_CONTROLLER(t), GTK_PHASE_CAPTURE);
    gtk_widget_add_controller(w, GTK_EVENT_CONTROLLER(t));
    return t;
}
static inline const char *tg_value_string(const GValue *v) { return G_VALUE_HOLDS_STRING(v) ? g_value_get_string(v) : NULL; }
/// Files from a file manager. Their list comes with the first motion.
static inline gpointer tg_drop_files(TW *w) {
    GtkDropTarget *t = gtk_drop_target_new(GDK_TYPE_FILE_LIST, GDK_ACTION_COPY);
    gtk_drop_target_set_preload(t, TRUE);
    gtk_widget_add_controller(w, GTK_EVENT_CONTROLLER(t));
    return t;
}
static inline const GValue *tg_drop_value(gpointer t) { return gtk_drop_target_get_value(GTK_DROP_TARGET(t)); }
/// The paths of a list of files, each ended by a byte no path is asked with.
static inline char *tg_paths(GSList *l) {
    GString *s = g_string_new(NULL);
    for (; l; l = l->next) {
        char *p = g_file_get_path(G_FILE(l->data));
        if (p) { g_string_append(s, p); g_string_append_c(s, '\x1f'); }
        g_free(p);
    }
    return g_string_free(s, FALSE);
}
static inline char *tg_value_paths(const GValue *v) {
    return v && G_VALUE_HOLDS(v, GDK_TYPE_FILE_LIST) ? tg_paths((GSList *)g_value_get_boxed(v)) : NULL;
}
/// The name of the row at a point, looking up from what is drawn there.
static inline const char *tg_named_at(TW *w, double x, double y, const char *prefix) {
    for (TW *a = gtk_widget_pick(w, x, y, GTK_PICK_DEFAULT); a && a != w; a = gtk_widget_get_parent(a))
        if (g_str_has_prefix(gtk_widget_get_name(a), prefix)) return gtk_widget_get_name(a);
    return NULL;
}
static inline void tg_cursor(TW *w, const char *name) { gtk_widget_set_cursor_from_name(w, name); }

// MARK: Drawing

static inline void tg_draw(TW *a, GtkDrawingAreaDrawFunc f, gpointer data, GDestroyNotify gone) { gtk_drawing_area_set_draw_func(GTK_DRAWING_AREA(a), f, data, gone); }
static inline void tg_draw_size(TW *a, int w, int h) {
    if (w > 0) gtk_drawing_area_set_content_width(GTK_DRAWING_AREA(a), w);
    if (h > 0) gtk_drawing_area_set_content_height(GTK_DRAWING_AREA(a), h);
}
static inline GdkRGBA tg_color(TW *w) {
    GdkRGBA c;
#if GTK_CHECK_VERSION(4, 10, 0)
    gtk_widget_get_color(w, &c);
#else
    gtk_style_context_get_color(gtk_widget_get_style_context(w), &c);
#endif
    return c;
}

static inline void tg_round_rect(cairo_t *c, double x, double y, double w, double h, double r) {
    cairo_new_sub_path(c);
    cairo_arc(c, x + w - r, y + r, r, -G_PI / 2, 0);
    cairo_arc(c, x + w - r, y + h - r, r, 0, G_PI / 2);
    cairo_arc(c, x + r, y + h - r, r, G_PI / 2, G_PI);
    cairo_arc(c, x + r, y + r, r, G_PI, 3 * G_PI / 2);
    cairo_close_path(c);
}
/// Small words that end at `right`, in the middle of `y`.
static inline void tg_draw_words(cairo_t *c, TW *w, const char *s, double right, double y) {
    PangoLayout *l = gtk_widget_create_pango_layout(w, s);
    PangoAttrList *a = pango_attr_list_new();
    pango_attr_list_insert(a, pango_attr_size_new_absolute(12 * PANGO_SCALE));
    pango_layout_set_attributes(l, a);
    int ww, hh;
    pango_layout_get_pixel_size(l, &ww, &hh);
    cairo_move_to(c, right - ww, y - hh / 2.0);
    pango_cairo_show_layout(c, l);
    pango_attr_list_unref(a);
    g_object_unref(l);
}

// MARK: Style

static inline void tg_css(gpointer *provider, const char *css) {
    GdkDisplay *d = gdk_display_get_default();
    if (!d) return;
    if (!*provider) {
        *provider = gtk_css_provider_new();
        gtk_style_context_add_provider_for_display(d, GTK_STYLE_PROVIDER(*provider), GTK_STYLE_PROVIDER_PRIORITY_USER + 1);
    }
    gtk_css_provider_load_from_string(GTK_CSS_PROVIDER(*provider), css);
}
/// 0 follows the desktop, 1 light, 2 dark.
static inline void tg_scheme(int look) {
    adw_style_manager_set_color_scheme(adw_style_manager_get_default(),
        look == 1 ? ADW_COLOR_SCHEME_FORCE_LIGHT : look == 2 ? ADW_COLOR_SCHEME_FORCE_DARK : ADW_COLOR_SCHEME_DEFAULT);
}
static inline gboolean tg_dark(void) { return adw_style_manager_get_dark(adw_style_manager_get_default()); }
static inline gpointer tg_style_manager(void) { return adw_style_manager_get_default(); }
static inline gboolean tg_animations(void) { gboolean v = TRUE; GtkSettings *s = gtk_settings_get_default(); if (s) g_object_get(s, "gtk-enable-animations", &v, NULL); return v; }

// MARK: Accessibility

static inline void tg_name(TW *w, const char *name) { gtk_accessible_update_property(GTK_ACCESSIBLE(w), GTK_ACCESSIBLE_PROPERTY_LABEL, name, -1); }
static inline void tg_describe(TW *w, const char *s) { gtk_accessible_update_property(GTK_ACCESSIBLE(w), GTK_ACCESSIBLE_PROPERTY_DESCRIPTION, s, -1); }
// Without the desktop's accessibility service GTK keeps a stand-in that can't
// announce, and crashes when asked to. Only the real ones are asked.
static inline void tg_announce(TW *w, const char *s) {
#if GTK_CHECK_VERSION(4, 14, 0)
    GtkATContext *c = gtk_accessible_get_at_context(GTK_ACCESSIBLE(w));
    if (!c) return;
    const char *kind = G_OBJECT_TYPE_NAME(c);
    gboolean real = !g_strcmp0(kind, "GtkAtSpiContext") || !g_strcmp0(kind, "GtkAccessKitContext");
    g_object_unref(c);
    if (real) gtk_accessible_announce(GTK_ACCESSIBLE(w), s, GTK_ACCESSIBLE_ANNOUNCEMENT_PRIORITY_MEDIUM);
#else
    (void)w; (void)s;
#endif
}

// MARK: Clipboard, links, notifications, files

static inline void tg_copy(const char *s) { GdkDisplay *d = gdk_display_get_default(); if (d) gdk_clipboard_set_text(gdk_display_get_clipboard(d), s); }
/// Like a password: managers that keep a history are asked not to keep it.
/// Returns what is on the clipboard now, to take it off again later.
static inline GdkContentProvider *tg_copy_secret(const char *s) {
    GdkDisplay *d = gdk_display_get_default();
    if (!d) return NULL;
    GBytes *hint = g_bytes_new_static("secret", 6);
    GValue v = G_VALUE_INIT;
    g_value_init(&v, G_TYPE_STRING);
    g_value_set_string(&v, s);
    GdkContentProvider *all[2] = { gdk_content_provider_new_for_value(&v), gdk_content_provider_new_for_bytes("x-kde-passwordManagerHint", hint) };
    g_value_unset(&v);
    g_bytes_unref(hint);
    GdkContentProvider *p = gdk_content_provider_new_union(all, 2);
    gdk_clipboard_set_content(gdk_display_get_clipboard(d), p);
    return p;
}
/// Takes it off, unless something else was copied since.
static inline void tg_copy_forget(GdkContentProvider *p) {
    GdkDisplay *d = gdk_display_get_default();
    if (d && gdk_clipboard_get_content(gdk_display_get_clipboard(d)) == p) gdk_clipboard_set_content(gdk_display_get_clipboard(d), NULL);
    g_object_unref(p);
}
static inline void tg_check_group(TW *c, TW *with) { gtk_check_button_set_group(GTK_CHECK_BUTTON(c), GTK_CHECK_BUTTON(with)); }
static inline void tg_launch(TW *win, const char *uri) {
    GtkUriLauncher *l = gtk_uri_launcher_new(uri);
    gtk_uri_launcher_launch(l, win ? GTK_WINDOW(win) : NULL, NULL, NULL, NULL);
    g_object_unref(l);
}
typedef void (*TGText)(const char *text, gpointer data);
typedef struct { TGText f; gpointer data; int save; } TGPending;
static inline void tg_paste_done(GObject *o, GAsyncResult *r, gpointer p) {
    TGPending *w = (TGPending *)p;
    char *s = gdk_clipboard_read_text_finish(GDK_CLIPBOARD(o), r, NULL);
    w->f(s, w->data); g_free(s); g_free(w);
}
static inline void tg_paste(gboolean primary, TGText f, gpointer data) {
    GdkDisplay *d = gdk_display_get_default();
    TGPending *w = g_new0(TGPending, 1); w->f = f; w->data = data;
    gdk_clipboard_read_text_async(primary ? gdk_display_get_primary_clipboard(d) : gdk_display_get_clipboard(d), NULL, tg_paste_done, w);
}
static inline void tg_file_done(GObject *o, GAsyncResult *r, gpointer p) {
    TGPending *w = (TGPending *)p;
    GFile *f = w->save ? gtk_file_dialog_save_finish(GTK_FILE_DIALOG(o), r, NULL) : gtk_file_dialog_open_finish(GTK_FILE_DIALOG(o), r, NULL);
    char *path = f ? g_file_get_path(f) : NULL;
    w->f(path, w->data);
    g_free(path); if (f) g_object_unref(f); g_free(w);
}
static inline void tg_file(TW *win, const char *title, const char *name, const char *folder, gboolean save, TGText f, gpointer data) {
    GtkFileDialog *d = gtk_file_dialog_new();
    gtk_file_dialog_set_title(d, title);
    if (name) gtk_file_dialog_set_initial_name(d, name);
    if (folder) { GFile *g = g_file_new_for_path(folder); gtk_file_dialog_set_initial_folder(d, g); g_object_unref(g); }
    TGPending *w = g_new0(TGPending, 1); w->f = f; w->data = data; w->save = save;
    if (save) gtk_file_dialog_save(d, GTK_WINDOW(win), NULL, tg_file_done, w); else gtk_file_dialog_open(d, GTK_WINDOW(win), NULL, tg_file_done, w);
    g_object_unref(d);
}
static inline void tg_files_done(GObject *o, GAsyncResult *r, gpointer p) {
    TGPending *w = (TGPending *)p;
    GListModel *m = w->save ? gtk_file_dialog_select_multiple_folders_finish(GTK_FILE_DIALOG(o), r, NULL) : gtk_file_dialog_open_multiple_finish(GTK_FILE_DIALOG(o), r, NULL);
    GSList *l = NULL;
    for (guint i = 0; m && i < g_list_model_get_n_items(m); i++) l = g_slist_append(l, g_list_model_get_item(m, i));
    char *all = l ? tg_paths(l) : NULL;
    w->f(all, w->data);
    g_free(all); g_slist_free_full(l, g_object_unref); if (m) g_object_unref(m); g_free(w);
}
/// Several files, or several folders, to upload.
static inline void tg_files(TW *win, const char *title, const char *yes, gboolean folders, TGText f, gpointer data) {
    GtkFileDialog *d = gtk_file_dialog_new();
    gtk_file_dialog_set_title(d, title);
    gtk_file_dialog_set_accept_label(d, yes);
    TGPending *w = g_new0(TGPending, 1); w->f = f; w->data = data; w->save = folders;
    if (folders) gtk_file_dialog_select_multiple_folders(d, GTK_WINDOW(win), NULL, tg_files_done, w); else gtk_file_dialog_open_multiple(d, GTK_WINDOW(win), NULL, tg_files_done, w);
    g_object_unref(d);
}
static inline const char *tg_downloads(void) { return g_get_user_special_dir(G_USER_DIRECTORY_DOWNLOAD); }
/// Shows a file in the file manager.
static inline void tg_show_file(TW *win, const char *path) {
    GFile *f = g_file_new_for_path(path);
    GtkFileLauncher *l = gtk_file_launcher_new(f);
    gtk_file_launcher_open_containing_folder(l, GTK_WINDOW(win), NULL, NULL, NULL);
    g_object_unref(l); g_object_unref(f);
}
/// The program for plain text, whatever the file is: the program for its own
/// type could run it.
static inline char *tg_text_editor(void) {
    GAppInfo *a = g_app_info_get_default_for_type("text/plain", FALSE);
    char *n = a ? g_strdup(g_app_info_get_name(a)) : NULL;
    if (a) g_object_unref(a);
    return n;
}
static inline gboolean tg_edit(const char *path) {
    GAppInfo *a = g_app_info_get_default_for_type("text/plain", FALSE);
    if (!a) return FALSE;
    GFile *f = g_file_new_for_path(path);
    GList *l = g_list_append(NULL, f);
    GdkAppLaunchContext *c = gdk_display_get_app_launch_context(gdk_display_get_default());
    gboolean ok = g_app_info_launch(a, l, G_APP_LAUNCH_CONTEXT(c), NULL);
    g_object_unref(c); g_list_free(l); g_object_unref(f); g_object_unref(a);
    return ok;
}
/// A notification whose click runs `app.show` with `target`.
static inline void tg_notify(GApplication *app, const char *id, const char *title, const char *body, const char *target) {
    GNotification *n = g_notification_new(title);
    g_notification_set_body(n, body);
    g_notification_set_default_action_and_target(n, "app.show", "s", target);
    g_application_send_notification(app, id, n);
    g_object_unref(n);
}
static inline void tg_action(GApplication *app, const char *name, gboolean takes, GCallback cb) {
    GSimpleAction *a = g_simple_action_new(name, takes ? G_VARIANT_TYPE_STRING : NULL);
    g_signal_connect(a, "activate", cb, NULL);
    g_action_map_add_action(G_ACTION_MAP(app), G_ACTION(a));
    g_object_unref(a);
}
static inline const char *tg_variant_string(GVariant *v) { return v ? g_variant_get_string(v, NULL) : NULL; }
static inline void tg_action_run(GApplication *app, const char *name, const char *arg) {
    g_action_group_activate_action(G_ACTION_GROUP(app), name, arg ? g_variant_new_string(arg) : NULL);
}

// MARK: Terminal

static inline TW *tg_terminal(void) { return vte_terminal_new(); }
static inline void tg_terminal_feed(TW *t, const char *b, gssize n) { vte_terminal_feed(VTE_TERMINAL(t), b, n); }
static inline void tg_terminal_colors(TW *t, const GdkRGBA *fg, const GdkRGBA *bg, const GdkRGBA *cursor, const GdkRGBA *palette) {
    vte_terminal_set_colors(VTE_TERMINAL(t), fg, bg, palette, 16);
    vte_terminal_set_color_cursor(VTE_TERMINAL(t), cursor);
}
static inline void tg_terminal_setup(TW *t, long lines) {
    VteTerminal *v = VTE_TERMINAL(t);
    vte_terminal_set_scrollback_lines(v, lines);
    vte_terminal_set_scroll_on_output(v, FALSE);
    vte_terminal_set_scroll_on_keystroke(v, TRUE);
    vte_terminal_set_mouse_autohide(v, TRUE);
    vte_terminal_set_audible_bell(v, FALSE);
    vte_terminal_set_allow_hyperlink(v, TRUE);
    vte_terminal_set_bold_is_bright(v, FALSE);
    vte_terminal_set_cell_height_scale(v, 1.15);
}
static inline void tg_terminal_font(TW *t, const char *family, double size) {
    PangoFontDescription *d = pango_font_description_from_string(family);
    pango_font_description_set_absolute_size(d, size * PANGO_SCALE);
    vte_terminal_set_font(VTE_TERMINAL(t), d);
    pango_font_description_free(d);
}
static inline void tg_terminal_backspace(TW *t, gboolean controlH) { vte_terminal_set_backspace_binding(VTE_TERMINAL(t), controlH ? VTE_ERASE_ASCII_BACKSPACE : VTE_ERASE_ASCII_DELETE); }
static inline void tg_terminal_cursor(TW *t, long *col, long *row) { vte_terminal_get_cursor_position(VTE_TERMINAL(t), col, row); }
static inline long tg_terminal_columns(TW *t) { return vte_terminal_get_column_count(VTE_TERMINAL(t)); }
static inline long tg_terminal_rows(TW *t) { return vte_terminal_get_row_count(VTE_TERMINAL(t)); }
static inline long tg_terminal_cell_height(TW *t) { return vte_terminal_get_char_height(VTE_TERMINAL(t)); }
static inline char *tg_terminal_range(TW *t, long r0, long c0, long r1, long c1) { return vte_terminal_get_text_range_format(VTE_TERMINAL(t), VTE_FORMAT_TEXT, r0, c0, r1, c1, NULL); }
static inline char *tg_terminal_selected(TW *t) { return vte_terminal_get_text_selected(VTE_TERMINAL(t), VTE_FORMAT_TEXT); }
static inline void tg_terminal_select_all(TW *t) { vte_terminal_select_all(VTE_TERMINAL(t)); }
static inline const char *tg_terminal_title(TW *t) { return vte_terminal_get_window_title(VTE_TERMINAL(t)); }
static inline const char *tg_terminal_folder(TW *t) { return vte_terminal_get_current_directory_uri(VTE_TERMINAL(t)); }
static inline GtkAdjustment *tg_terminal_adjustment(TW *t) { return gtk_scrollable_get_vadjustment(GTK_SCROLLABLE(t)); }
static inline gboolean tg_terminal_search(TW *t, const char *pattern) {
    if (!pattern) { vte_terminal_search_set_regex(VTE_TERMINAL(t), NULL, 0); return TRUE; }
    // PCRE2_CASELESS | PCRE2_MULTILINE | PCRE2_UTF
    VteRegex *r = vte_regex_new_for_search(pattern, -1, 0x00000008u | 0x00000400u | 0x00080000u, NULL);
    if (!r) return FALSE;
    vte_terminal_search_set_regex(VTE_TERMINAL(t), r, 0);
    vte_terminal_search_set_wrap_around(VTE_TERMINAL(t), TRUE);
    vte_regex_unref(r);
    return TRUE;
}
static inline gboolean tg_terminal_find(TW *t, gboolean up) { return up ? vte_terminal_search_find_previous(VTE_TERMINAL(t)) : vte_terminal_search_find_next(VTE_TERMINAL(t)); }
static inline void tg_terminal_links(TW *t) {
    VteRegex *r = vte_regex_new_for_match("https?://[^\\s<>\"'`]+[^\\s<>\"'`.,;:!?)\\]}]", -1, 0x00000008u | 0x00000400u | 0x00080000u, NULL);
    if (!r) return;
    int tag = vte_terminal_match_add_regex(VTE_TERMINAL(t), r, 0);
    vte_terminal_match_set_cursor_name(VTE_TERMINAL(t), tag, "pointer");
    vte_regex_unref(r);
}
static inline char *tg_terminal_link_at(TW *t, double x, double y) {
    char *s = vte_terminal_check_hyperlink_at(VTE_TERMINAL(t), x, y);
    return s ? s : vte_terminal_check_match_at(VTE_TERMINAL(t), x, y, NULL);
}

/// Starts `path` on a terminal of its own. Between fork and exec only calls
/// that are safe there are made. Returns the pid, or -1.
static inline pid_t tg_spawn(const char *path, char *const argv[], char *const envp[], int columns, int rows, int *fd) {
    struct winsize ws = { (unsigned short)rows, (unsigned short)columns, 0, 0 };
    pid_t pid = forkpty(fd, NULL, NULL, &ws);
    if (pid == 0) {
        sigset_t none; sigemptyset(&none); sigprocmask(SIG_SETMASK, &none, NULL);
        for (int s = 1; s < 32; s++) if (s != SIGKILL && s != SIGSTOP) signal(s, SIG_DFL);
        for (int f = 3; f < 1024; f++) close(f);
        execve(path, argv, envp);
        _exit(127);
    }
    return pid;
}
static inline void tg_resize(int fd, int columns, int rows) { struct winsize ws = { (unsigned short)rows, (unsigned short)columns, 0, 0 }; ioctl(fd, TIOCSWINSZ, &ws); }
/// 1 when a shell is open on the server (ssh put its terminal in raw mode), 0 when not, -1 when ssh is gone.
static inline int tg_is_raw(int fd) { struct termios t; if (fd < 0 || tcgetattr(fd, &t) != 0) return -1; return (t.c_lflag & ICANON) ? 0 : 1; }
static inline int tg_status_exited(int s) { return WIFEXITED(s); }
static inline int tg_status_code(int s) { return WEXITSTATUS(s); }

/// Calls `f` while there is something to read (or to write), after the screen
/// was drawn, so much output never freezes the window.
static inline guint tg_watch_fd(int fd, gboolean writing, GUnixFDSourceFunc f, gpointer data, GDestroyNotify gone) {
    return g_unix_fd_add_full(writing ? G_PRIORITY_DEFAULT : GDK_PRIORITY_REDRAW + 5, fd, writing ? G_IO_OUT : (GIOCondition)(G_IO_IN | G_IO_HUP | G_IO_ERR), f, data, gone);
}
static inline void tg_watch_child(pid_t pid, GChildWatchFunc f, gpointer data, GDestroyNotify gone) { g_child_watch_add_full(G_PRIORITY_DEFAULT_IDLE + 10, pid, f, data, gone); }
static inline void tg_nonblocking(int fd) { g_unix_set_fd_nonblocking(fd, TRUE, NULL); }
static inline void tg_terminal_paste(TW *t, const char *s) { vte_terminal_paste_text(VTE_TERMINAL(t), s); }
static inline void tg_terminal_unselect(TW *t) { vte_terminal_unselect_all(VTE_TERMINAL(t)); }
static inline void tg_terminal_blink(TW *t, gboolean on) { vte_terminal_set_cursor_blink_mode(VTE_TERMINAL(t), on ? VTE_CURSOR_BLINK_SYSTEM : VTE_CURSOR_BLINK_OFF); }
static inline TW *tg_scrollbar(GtkAdjustment *a) { return gtk_scrollbar_new(GTK_ORIENTATION_VERTICAL, a); }
static inline void tg_claim(gpointer gesture) { gtk_gesture_set_state(GTK_GESTURE(gesture), GTK_EVENT_SEQUENCE_CLAIMED); }
static inline gboolean tg_online(void) { return g_network_monitor_get_network_available(g_network_monitor_get_default()); }
static inline gpointer tg_network(void) { return g_network_monitor_get_default(); }
/// Fixed-width font families, one name on each line. The caller frees it.
static inline char *tg_mono_fonts(TW *w) {
    PangoFontFamily **f; int n; GString *s = g_string_new(NULL);
    pango_context_list_families(gtk_widget_get_pango_context(w), &f, &n);
    for (int i = 0; i < n; i++) if (pango_font_family_is_monospace(f[i])) g_string_append_printf(s, "%s\n", pango_font_family_get_name(f[i]));
    g_free(f);
    return g_string_free(s, FALSE);
}

// MARK: The desktop's keyring (Secret Service)

static inline const SecretSchema *tg_schema(void) {
    static const SecretSchema s = { "io.github.k4but0s4n.Tunnels.Password", SECRET_SCHEMA_NONE, { { "account", SECRET_SCHEMA_ATTRIBUTE_STRING }, { NULL, (SecretSchemaAttributeType)0 } } };
    return &s;
}
static inline gboolean tg_secret_save(const char *account, const char *label, const char *password, gboolean keep, char **problem) {
    GError *e = NULL;
    gboolean ok = secret_password_store_sync(tg_schema(), keep ? SECRET_COLLECTION_DEFAULT : SECRET_COLLECTION_SESSION, label, password, NULL, &e, "account", account, NULL);
    if (e) { if (problem) *problem = g_strdup(e->message); g_error_free(e); }
    return ok;
}
static inline char *tg_secret_load(const char *account) { return secret_password_lookup_sync(tg_schema(), NULL, NULL, "account", account, NULL); }
static inline void tg_secret_free(char *s) { if (s) secret_password_free(s); }
static inline gboolean tg_secret_forget(const char *account) { return secret_password_clear_sync(tg_schema(), NULL, NULL, "account", account, NULL); }

#endif
