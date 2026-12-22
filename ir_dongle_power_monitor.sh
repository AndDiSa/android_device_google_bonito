#!/vendor/bin/sh
# IR Blaster Dongle Power Manager for LineageOS (Google Pixel 3a / 3a XL - bonito/sargo)
# Manages 5V VBUS OTG power and USB driver binding for IR Blaster dongles.

PORT=19850

log_msg() {
  echo "IRBlasterDaemon: $1" > /dev/kmsg 2>/dev/null
}

# Check if a sysfs USB device path corresponds to a known IR Blaster dongle
is_ir_dongle() {
  local dev_path="$1"
  [ -f "$dev_path/idVendor" ] && [ -f "$dev_path/idProduct" ] || return 1

  # Convert hex IDs to lowercase
  local vid=$(cat "$dev_path/idVendor" 2>/dev/null | tr '[:upper:]' '[:lower:]')
  local pid=$(cat "$dev_path/idProduct" 2>/dev/null | tr '[:upper:]' '[:lower:]')

  case "$vid" in
    "045c") # ElkSmart family
      case "$pid" in
        "0131"|"0132"|"0134"|"014a"|"0184"|"0195"|"02aa") return 0 ;;
      esac
      ;;
    "10c4"|"045e") # Tiqiaa / ZaZa family
      [ "$pid" = "8468" ] && return 0
      ;;
  esac

  return 1
}

# Control USB bus power state
# 1 = App active / resume (power on 5V VBUS, bind dongle)
# 0 = App stopped / background (cut 5V VBUS power, unbind dongle)
manage_ir_dongles() {
  local target_state="$1"

  if [ "$target_state" = "1" ]; then
    log_msg "Enabling USB bus power (port_type -> dual)..."
    # 1. Restore Type-C Dual Role Port mode to enable 5V VBUS boost power
    for pt in /sys/class/typec/*/port_type; do
      [ -f "$pt" ] && echo "dual" > "$pt" 2>/dev/null
    done

    # 2. Re-bind any IR dongles that may have been left unbound
    for dev in /sys/bus/usb/devices/*; do
      if [ -d "$dev" ] && is_ir_dongle "$dev"; then
        local dev_name=$(basename "$dev")
        if [ ! -e "$dev/driver" ]; then
          log_msg "Binding dongle ($dev_name)..."
          echo -n "$dev_name" > /sys/bus/usb/drivers/usb/bind 2>/dev/null
        fi
      fi
    done
  else
    log_msg "Disabling USB bus power (unbind + port_type -> sink)..."
    # 1. Cleanly unbind any active IR dongle driver before cutting power
    for dev in /sys/bus/usb/devices/*; do
      if [ -d "$dev" ] && is_ir_dongle "$dev"; then
        local dev_name=$(basename "$dev")
        if [ -e "$dev/driver" ]; then
          log_msg "Unbinding dongle ($dev_name)..."
          echo -n "$dev_name" > /sys/bus/usb/drivers/usb/unbind 2>/dev/null
        fi
      fi
    done

    # 2. Set Type-C port to sink-only mode to completely cut 5V VBUS boost power
    for pt in /sys/class/typec/*/port_type; do
      [ -f "$pt" ] && echo "sink" > "$pt" 2>/dev/null
    done
  fi
}

# Worker mode: executed by toybox nc for an active client connection.
# stdin and stdout are the connected socket.
if [ "$1" = "--worker" ]; then
  log_msg "Client connected to root daemon"
  while read -r cmd; do
    cmd=$(echo "$cmd" | tr -d '\r')
    case "$cmd" in
      1|on|bind|resume|active)
        manage_ir_dongles 1
        ;;
      0|off|unbind|pause|inactive)
        manage_ir_dongles 0
        ;;
    esac
  done
  log_msg "Client disconnected; powering down USB bus failsafe..."
  manage_ir_dongles 0
  exit 0
fi

# Ensure dongles are initially powered down on daemon startup
manage_ir_dongles 0

# Locate toybox binary (prefer /system/bin/toybox which contains nc)
TOYBOX="/system/bin/toybox"
[ -x "$TOYBOX" ] || TOYBOX="/vendor/bin/toybox"
[ -x "$TOYBOX" ] || TOYBOX="toybox"

log_msg "Starting socket listener on port $PORT with $TOYBOX..."

# Event loop: listens on localhost TCP port 19850
while true; do
  # Listen for connection from IR Blaster app and handle each client via worker
  $TOYBOX nc -4 -n -l -p "$PORT" -s 127.0.0.1 /vendor/bin/sh /vendor/bin/ir_dongle_power_monitor.sh --worker 2>>/dev/kmsg
  
  # When client finishes / nc exits, ensure power down failsafe
  manage_ir_dongles 0

  # Failsafe pause before listening again
  sleep 0.5
done
