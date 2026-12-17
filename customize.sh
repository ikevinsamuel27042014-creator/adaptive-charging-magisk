ui_print "- Setting script permissions..."
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm_recursive "$MODPATH/scripts" 0 0 0755 0755
