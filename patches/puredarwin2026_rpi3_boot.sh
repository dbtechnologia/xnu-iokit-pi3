diff --git a/src/devtree.c b/src/devtree.c
--- a/src/devtree.c
+++ b/src/devtree.c
@@ -12,3 +12,4 @@
 // /defaults serial-device points at /arm-io/uart0, kept far above dtc's phandles
 // an imported board tree brings its own and the kernel takes the first match
 #define XNU_LOADER_UART0_PHANDLE 0x7ff00001
+#define XNU_LOADER_UART1_PHANDLE 0x7ff00002
@@ -1743,12 +1744,22 @@
       CHAR8 name[8] = { 'c', 'p', 'u', '@', 0, 0, 0, 0 };
       DeviceTreeNode *cpu = dt_create_node(ctx);
 
+#if defined(XNU_LOADER_PLATFORM_BCM2837)
+      // BCM2837's built-in IOKit personalities match cpu0..cpu3.
       if (ci >= 10) {
+        name[3] = (CHAR8)('0' + (ci / 10));
+        name[4] = (CHAR8)('0' + (ci % 10));
+      } else {
+        name[3] = (CHAR8)('0' + ci);
+      }
+#else
+      if (ci >= 10) {
         name[4] = (CHAR8)('0' + (ci / 10));
         name[5] = (CHAR8)('0' + (ci % 10));
       } else {
         name[4] = (CHAR8)('0' + ci);
       }
+#endif
       dt_prop_str(ctx, cpu, "name", name);
       dt_prop_str(ctx, cpu, "device_type", "cpu");
       dt_prop_str(ctx, cpu, "state", ci == boot_index ? "running" : "waiting");
@@ -1867,7 +1878,22 @@
     UINT64 ranges[3] = { 0, 0x3F000000ULL, 0x01000000ULL };
     dt_prop(ctx, armio, "ranges", ranges, sizeof(ranges));
   }
+#if defined(XNU_LOADER_PLATFORM_BCM2837)
+  {
+    // GPIO14/15 carry the AUX mini-UART; PL011 remains assigned to Bluetooth.
+    // pe_serial.c maps back 0x40 bytes to AUX_ENABLES and uses core_freq=250.
+    DeviceTreeNode *uart1 = dt_create_node(ctx);
+    UINT64 uart_reg[2] = { 0x215040, 0x40 };
+    dt_prop_str(ctx, uart1, "name", "uart1");
+    dt_prop_u32(ctx, uart1, "AAPL,phandle", XNU_LOADER_UART1_PHANDLE);
+    dt_prop(ctx, uart1, "reg", uart_reg, sizeof(uart_reg));
+    dt_prop_str(ctx, uart1, "compatible", "brcm,bcm2835-aux-uart");
+    dt_prop_u32(ctx, uart1, "clock-frequency", 250000000);
+    dt_prop_u32(ctx, uart1, "current-speed", 115200);
+    dt_add_child(ctx, armio, uart1);
+  }
 #endif
+#endif
 
 #if defined(XNU_LOADER_PLATFORM_GENERIC)
   // only boards whose tree has a generic ecam host bridge, qemu virt's
@@ -1914,6 +1938,7 @@
     return status;
   }
 #else
+#if !defined(XNU_LOADER_PLATFORM_BCM2837)
   // AppleI386GenericPlatform matches on these two root properties
   // without them no IOKit driver starts and XNU hangs waiting for root
   dt_prop_str(ctx, root, "compatible", "ACPI");
@@ -1927,6 +1952,7 @@
 #else
   dt_prop_str(ctx, root, "model", "ACPI");
 #endif
+#endif
 #if defined(__aarch64__) && defined(XNU_LOADER_PLATFORM_GENERIC)
   // a real board's enabled devices come over from its tree so the platform expert publishes nubs
   // for them, QEMU virt keeps the tree it always had
@@ -1934,8 +1960,22 @@
   if (g_board.from_fdt && !g_board.is_qemu_virt)
     dt_import_fdt(ctx, root, chosen, idle_states);
 #endif
+#elif defined(__aarch64__) && defined(XNU_LOADER_PLATFORM_BCM2837)
+  // BCM2837 is bare metal too: import the firmware FDT so IOKit receives the
+  // actual /soc devices, interrupt wiring and board identity. A missing FDT
+  // is fatal; an empty synthetic /arm-io tree cannot enumerate this board.
+#if !defined(XNU_LOADER_NO_FDT_IMPORT)
+  status = dt_import_fdt(ctx, root, chosen, idle_states);
+  if (EFI_ERROR(status)) {
+    log_error(L"DT: BCM2837 requires the firmware FDT (status 0x%lx)\r\n", (UINT64)status);
+    uefi_call_wrapper(ctx->bs->FreePages, 2, dt_addr, XNU_DEVTREE_PAGES);
+    return status;
+  }
+#else
+  return EFI_UNSUPPORTED;
 #endif
 #endif
+#endif
   dt_add_child(ctx, root, chosen);
 
   // XNU's IODTPlatformExpert requires the standard NVRAM options node
@@ -1995,8 +2035,11 @@
     if (g_board.uart_kind != FDT_UART_NONE)
       dt_prop_u32(ctx, defaults, "serial-device", XNU_LOADER_UART0_PHANDLE);
 #endif
+#elif defined(XNU_LOADER_PLATFORM_BCM2837)
+    // The physical Pi uses the AUX mini-UART on GPIO14/15; PL011 stays with Bluetooth.
+    dt_prop_u32(ctx, defaults, "serial-device", XNU_LOADER_UART1_PHANDLE);
 #else
-    dt_prop_u32(ctx, defaults, "vmm-present", 1);
+    // Non-generic hardware targets are physical boards, not virtual machines.
 #endif
     dt_add_child(ctx, root, defaults);
   }
diff --git a/src/devtree-fdt.c b/src/devtree-fdt.c
--- a/src/devtree-fdt.c
+++ b/src/devtree-fdt.c
@@ -30,6 +30,9 @@
   BOOLEAN cpus_shell;
   // status says the device is off, or the node is a pin controller whose children are pin groups
   BOOLEAN disabled, is_pinctrl;
+  // BCM2837 firmware FDT normalization for the built-in XNU personalities.
+  BOOLEAN bcm_soc;
+  UINT32 irq_kind;
   // the first address in reg, a cpu node's hart id
   BOOLEAN have_reg;
   UINT64 reg;
@@ -37,9 +40,13 @@
 
 // every node with both a phandle and #interrupt-cells, an interrupts-extended target
 typedef struct {
-  UINT32 phandle, cells;
+  UINT32 phandle, cells, kind;
 } IrqController;
 
+#define BCM2837_IRQ_KIND_NONE    0
+#define BCM2837_IRQ_KIND_ARMCTRL 1
+#define BCM2837_IRQ_KIND_LOCAL   2
+
 static IrqController irq_controllers[MAX_IRQ_CONTROLLERS];
 static UINT32 irq_controller_count;
 
@@ -72,6 +79,25 @@
   return m <= n && str_eq(s + n - m, suffix);
 }
 
+#if defined(XNU_LOADER_PLATFORM_BCM2837)
+static const CHAR8 *bcm2837_node_name(const CHAR8 *name) {
+  if (str_prefix(name, "gpio@")) return "gpio";
+  if (str_prefix(name, "aux@")) return "aux";
+  if (str_prefix(name, "local_intc@")) return "local-intc";
+  if (str_prefix(name, "interrupt-controller@")) return "intc";
+  if (str_prefix(name, "sdhci@")) return "sdhci";
+  if (str_prefix(name, "mmc@")) return "sdhost";
+  if (str_eq(name, "serial@7e201000")) return "bt-uart";
+  if (str_prefix(name, "dma@")) return "dma";
+  if (str_prefix(name, "usb@")) return "usb";
+  if (str_prefix(name, "pwm@")) return "pwm";
+  if (str_prefix(name, "v3d@")) return "v3d";
+  if (str_eq(name, "mailbox@7e00b840")) return "vchiq";
+  if (str_eq(name, "mailbox@7e00b880")) return "mbox";
+  return name;
+}
+#endif
+
 static UINTN str_len(const CHAR8 *s) {
   UINTN n = 0;
   while (s[n])
@@ -170,6 +196,13 @@
 static void import_prop(AppContext *ctx, FdtLevel *lv, const CHAR8 *name, const UINT8 *v,
                         UINT32 len) {
   DeviceTreeNode *node = lv->node;
+#if defined(XNU_LOADER_PLATFORM_BCM2837)
+  if (str_eq(name, "#interrupt-cells") && lv->is_irq_controller &&
+      lv->irq_kind != BCM2837_IRQ_KIND_NONE) {
+    add_u32(ctx, node, name, 1);
+    return;
+  }
+#endif
   UINT8 stack_buf[256];
   UINT8 *out = stack_buf;
 
@@ -289,9 +322,17 @@
     } else if (str_eq(pname, "status") && looks_like_strings(v, len)) {
       lv->disabled = !str_eq((const CHAR8 *)v, "okay") && !str_eq((const CHAR8 *)v, "ok");
     } else if (str_eq(pname, "compatible") && looks_like_strings(v, len)) {
-      for (UINT32 o = 0; o < len; o += (UINT32)str_len((const CHAR8 *)v + o) + 1)
-        if (str_suffix((const CHAR8 *)v + o, "-pinctrl") || str_suffix((const CHAR8 *)v + o, "-pio"))
+      for (UINT32 o = 0; o < len; o += (UINT32)str_len((const CHAR8 *)v + o) + 1) {
+        const CHAR8 *compatible = (const CHAR8 *)v + o;
+        if (str_suffix(compatible, "-pinctrl") || str_suffix(compatible, "-pio"))
           lv->is_pinctrl = TRUE;
+#if defined(XNU_LOADER_PLATFORM_BCM2837)
+        if (str_eq(compatible, "brcm,bcm2836-armctrl-ic"))
+          lv->irq_kind = BCM2837_IRQ_KIND_ARMCTRL;
+        else if (str_eq(compatible, "brcm,bcm2836-l1-intc"))
+          lv->irq_kind = BCM2837_IRQ_KIND_LOCAL;
+#endif
+      }
     }
     st += 12 + ((len + 3) & ~3U);
   }
@@ -310,7 +351,8 @@
       scan_node(st, strings, &scratch, &phandle, &icells);
       if (phandle && icells != ~0U && irq_controller_count < MAX_IRQ_CONTROLLERS) {
         irq_controllers[irq_controller_count].phandle = phandle;
-        irq_controllers[irq_controller_count++].cells = icells;
+        irq_controllers[irq_controller_count].cells = icells;
+        irq_controllers[irq_controller_count++].kind = scratch.irq_kind;
       }
     } else if (tok == FDT_PROP) {
       st += 8 + ((be32(st) + 3) & ~3U);
@@ -320,16 +362,49 @@
   }
 }
 
-static BOOLEAN irq_controller_cells(UINT32 phandle, UINT32 *cells) {
+static BOOLEAN irq_controller_info(UINT32 phandle, UINT32 *cells, UINT32 *kind) {
   for (UINT32 i = 0; i < irq_controller_count; i++) {
     if (irq_controllers[i].phandle == phandle) {
-      *cells = irq_controllers[i].cells;
+      if (cells) *cells = irq_controllers[i].cells;
+      if (kind) *kind = irq_controllers[i].kind;
       return TRUE;
     }
   }
   return FALSE;
 }
 
+static BOOLEAN irq_controller_cells(UINT32 phandle, UINT32 *cells) {
+  return irq_controller_info(phandle, cells, NULL);
+}
+
+#if defined(XNU_LOADER_PLATFORM_BCM2837)
+static BOOLEAN bcm2837_flatten_irq(UINT32 kind, UINT32 cells, const UINT8 *v,
+                                   UINT32 len, UINT32 *flat, UINT32 *flat_count) {
+  if (cells != 2 || len % 8 != 0 || len / 8 > 64)
+    return FALSE;
+  *flat_count = len / 8;
+  for (UINT32 i = 0; i < *flat_count; i++) {
+    UINT32 bank = be32(v + 8 * i);
+    UINT32 bit = be32(v + 8 * i + 4);
+    if (kind == BCM2837_IRQ_KIND_LOCAL) {
+      flat[i] = bank;
+    } else if (kind == BCM2837_IRQ_KIND_ARMCTRL) {
+      if (bank == 0 && bit < 8)
+        flat[i] = 64 + bit;
+      else if (bank == 1 && bit < 32)
+        flat[i] = bit;
+      else if (bank == 2 && bit < 32)
+        flat[i] = 32 + bit;
+      else
+        return FALSE;
+    } else {
+      return FALSE;
+    }
+  }
+  return TRUE;
+}
+#endif
+
 // interrupts-extended on a device becomes interrupts plus one interrupt-parent per interrupt,
 // the form IODTFindInterruptParent indexes, since iokit never reads interrupts-extended
 static BOOLEAN split_interrupts_extended(AppContext *ctx, DeviceTreeNode *node, const UINT8 *v,
@@ -428,6 +503,9 @@
       lv->size_cells = 1;
       UINT32 phandle = 0, icells = 0;
       scan_node(st, strings, lv, &phandle, &icells);
+#if defined(XNU_LOADER_PLATFORM_BCM2837)
+      lv->bcm_soc = depth == 1 && str_eq(name, "soc");
+#endif
       lv->parent_addr_cells = up ? up->addr_cells : 2;
       lv->parent_size_cells = up ? up->size_cells : 1;
       if (!lv->own_irq_parent && up)
@@ -452,8 +530,21 @@
         lv->node = dt_create_node(ctx);
         if (!lv->node)
           return EFI_OUT_OF_RESOURCES;
-        add_str(ctx, lv->node, "name", name);
-        dt_add_child(ctx, up->node, lv->node);
+        const CHAR8 *node_name = name;
+        DeviceTreeNode *parent_node = up->node;
+#if defined(XNU_LOADER_PLATFORM_BCM2837)
+        if (depth == 2 && up->bcm_soc) {
+          node_name = bcm2837_node_name(name);
+          if (str_prefix(name, "local_intc@"))
+            parent_node = root; /* L1 controller is a root sibling, outside the VC bus */
+        }
+#endif
+        add_str(ctx, lv->node, "name", node_name);
+#if defined(XNU_LOADER_PLATFORM_BCM2837)
+        if (node_name != name)
+          add_str(ctx, lv->node, "pd,linux-node-name", name);
+#endif
+        dt_add_child(ctx, parent_node, lv->node);
         nodes++;
       }
       // iokit's address resolution assumes 1 size cell where a bus says nothing
@@ -502,8 +593,13 @@
       // the root keeps the loader's compatible and model, the platform expert matches on them,
       // the board's own identity goes under pd,board-* names
       if (depth == 1 && (str_eq(pname, "compatible") || str_eq(pname, "model"))) {
+#if defined(XNU_LOADER_PLATFORM_BCM2837)
+        // The BCM2837 root is the real board identity, not the loader's ACPI fallback.
+        add_prop(ctx, lv->node, pname, v, len);
+#else
         add_prop(ctx, lv->node, str_eq(pname, "model") ? (const CHAR8 *)"pd,board-model"
                                                      : (const CHAR8 *)"pd,board-compatible", v, len);
+#endif
         continue;
       }
 #endif
@@ -514,6 +610,18 @@
         continue;
       if (split && (str_eq(pname, "interrupts") || str_eq(pname, "interrupt-parent")))
         continue;
+#if defined(XNU_LOADER_PLATFORM_BCM2837)
+      if (str_eq(pname, "interrupts") && lv->irq_parent) {
+        UINT32 cells = 0, kind = BCM2837_IRQ_KIND_NONE, flat[64], flat_count = 0;
+        if (irq_controller_info(lv->irq_parent, &cells, &kind) &&
+            kind != BCM2837_IRQ_KIND_NONE) {
+          if (!bcm2837_flatten_irq(kind, cells, v, len, flat, &flat_count))
+            return EFI_COMPROMISED_DATA;
+          add_prop(ctx, lv->node, pname, flat, flat_count * sizeof(flat[0]));
+          continue;
+        }
+      }
+#endif
       import_prop(ctx, lv, pname, v, len);
       // an inherited interrupt-parent is written onto the device itself
       if (str_eq(pname, "interrupts") && !lv->own_irq_parent && lv->irq_parent &&