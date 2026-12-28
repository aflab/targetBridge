#ifndef TB_LISTEN_MENU_H
#define TB_LISTEN_MENU_H

/* "Network Interface" menu in the receiver's menu bar: "All interfaces" plus
 * every interface with an IPv4 address, the current one checked.
 * Choosing an item stores the request; the main loop applies it with
 * tb_listen_menu_take_choice(), so sockets are never touched from inside
 * AppKit's event handling. */

void tb_listen_menu_install(void);

/* Current interface ("" = all) and whether it may be changed right now
 * (not while a sender is connected). Cheap; call whenever either changes. */
void tb_listen_menu_update(const char *current_interface, int enabled);

/* 1 and the chosen interface name ("" = all) if the user picked one since
 * the last call, else 0. out must hold at least 16 bytes. */
int tb_listen_menu_take_choice(char *out, unsigned long out_size);

#endif
