# убедиться, что вставки ещё нет (вывод должен быть пустым):
grep -n 'g_str_is_ascii(ifname)' src/nm-amneziawg-service.c

cat > ifname.patch <<'EOF'
--- a/src/nm-amneziawg-service.c
+++ b/src/nm-amneziawg-service.c
@@ -136,6 +136,14 @@
 static gchar *
 generate_interface_name_from_connection(NMConnection *connection)
 {
+    const char *ifname = nm_connection_get_interface_name(connection);
+    if (ifname && *ifname) {
+        if (g_str_is_ascii(ifname) && strlen(ifname) <= 15)
+            return g_strdup(ifname);
+        g_warning("connection.interface-name '%s' is invalid "
+                  "(>15 chars or non-ASCII), falling back to UUID-based name",
+                  ifname);
+    }
     const char *uuid = nm_connection_get_uuid(connection);
     if (!uuid || !*uuid) {
         return generate_unique_interface_name();
EOF

patch -p1 --fuzz=3 src/nm-amneziawg-service.c < ifname.patch

nmdown awg-tun0

git clone https://github.com/vovochka404/network-manager-amneziawg.git

git apply --3way ifname-final.patch
git commit -m "Honor connection.interface-name for tunnel device"

systemctl restart NetworkManager
nmup awg-tun0
ip link show awg-tun0
