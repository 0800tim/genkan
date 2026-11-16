#!/usr/bin/env bash
# The ONLY thing Genkan runs on the host: a tiny loop whose single job is to
# find the kids' USB NIC (by MAC, from config.env) and hand it into the
# gateway container's network namespace. Everything else, addresses, firewall,
# DHCP, DNS, lives inside the container and cannot touch the host.
#
# It re-runs the handover whenever either side disappears: USB replug returns
# the NIC to the host (the kernel does that when a namespace dies, and on
# physical hot-add), and a container restart creates a fresh namespace.
set -u
CONF="${KIDS_CONF:-/etc/kids-network/config.env}"
. "$CONF" || { echo "warden: cannot read $CONF" >&2; exit 1; }
: "${KIDS_NIC_MAC:?KIDS_NIC_MAC must be set in config.env}"
CONTAINER="${GW_CONTAINER:-genkan-gw}"
MAC="$(echo "$KIDS_NIC_MAC" | tr 'A-F' 'a-f')"
log(){ echo "warden: $*"; }

# USB path of the adapter, used to reset it if it disappears. Discovered by
# MAC, which only works while the netdev is visible on the host. It is also
# written to a file, because the moment this matters most is the one where
# discovery fails: the warden restarted (a deploy does that) while the NIC
# was in a container namespace that had just been destroyed, so it was in
# neither place, the path came back empty, and the loop below had no way to
# reset the adapter. That left a household off the air until somebody
# replugged the dongle. Seen on 2026-08-31; the file is the fix.
USB_PATH_FILE="${KIDS_STATE_DIR:-/var/lib/genkan}/kids-nic-usb-path"
find_usb_path(){
  local d n
  for d in /sys/bus/usb/devices/*/; do
    for n in "$d"net/*/; do
      [ -e "$n/address" ] || continue
      [ "$(cat "$n/address" 2>/dev/null)" = "$MAC" ] && { basename "$d"; return 0; }
    done
  done 2>/dev/null
  return 1
}
USB_PATH="$(find_usb_path || true)"
if [ -n "$USB_PATH" ]; then
  log "adapter is USB device $USB_PATH (can auto-reset)"
  printf '%s\n' "$USB_PATH" > "$USB_PATH_FILE" 2>/dev/null || true
elif [ -s "$USB_PATH_FILE" ]; then
  USB_PATH="$(tr -d ' \t\r\n' < "$USB_PATH_FILE")"
  log "adapter not visible right now; last seen as USB device $USB_PATH (can auto-reset)"
fi

host_iface_by_mac(){
  local d
  for d in /sys/class/net/*; do
    [ -e "$d/address" ] || continue
    if [ "$(cat "$d/address")" = "$MAC" ]; then basename "$d"; return 0; fi
  done
  return 1
}

# The host's route to the island, through the gateway's uplink. Without it a
# camera hub on this host has no way to address a camera at all. A route opens
# nothing: the gateway drops every conversation started into the island from
# out here except RTSP and ONVIF to a camera a parent has named
# (DECISIONS.md, "A camera hub on the host", 2026-11-16). Kept every pass,
# because a container restart can move the gateway to a new bridge address.
ISLAND="${KIDS_SUBNET:-192.168.60.0/24}"
keep_island_route(){
  local gwip
  gwip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' "$CONTAINER" 2>/dev/null | awk '{print $1}')
  [[ "$gwip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 0
  case "$(ip -4 route show "$ISLAND" 2>/dev/null)" in *"via $gwip "*) return 0;; esac
  ip route replace "$ISLAND" via "$gwip" 2>/dev/null \
    && log "host route to the island ($ISLAND) via the gateway ($gwip)"
}
# And pin this host's own address to its own MAC inside the gateway, so a
# container sharing the gateway's bridge cannot answer ARP for the host and
# collect the camera hub's replies: the hub is "this host's address", and the
# gateway should only ever deliver to this host. The bridge, its MAC and its
# address are read here, on the host, where they cannot be forged.
pin_host_in_gateway(){
  local pid="$1" gwip dev mac me
  gwip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' "$CONTAINER" 2>/dev/null | awk '{print $1}')
  [[ "$gwip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 0
  dev=$(ip -4 route get "$gwip" 2>/dev/null | awk '{for (i=1;i<NF;i++) if ($i=="dev") {print $(i+1); exit}}')
  [ -n "$dev" ] && [ -r "/sys/class/net/$dev/address" ] || return 0
  mac=$(cat "/sys/class/net/$dev/address")
  me=$(ip -4 -o addr show dev "$dev" 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)
  [ -n "$me" ] || return 0
  case "$(nsenter -t "$pid" -n ip neigh show "$me" dev eth0 2>/dev/null)" in *"lladdr $mac PERMANENT"*) return 0;; esac
  nsenter -t "$pid" -n ip neigh replace "$me" lladdr "$mac" dev eth0 nud permanent 2>/dev/null \
    && log "pinned the host ($me, $mac) inside the gateway"
}

# Transmit checksum offload off on kids0. Found on the first live camera hub
# run (2026-11-17): a TCP packet this host sends to the island, forwarded by
# the gateway out of the USB adapter, left with a checksum the camera
# silently dropped, while the same connection made from the gateway itself
# worked. Turning offload off on the adapter fixed it at once. Internet
# traffic to the island arrives with its checksums already complete, so the
# cost is the host's own few connections. Every pass, because a replug or a
# container restart brings the adapter back with the driver's default.
keep_kids0_checksums(){
  local pid="$1"
  command -v ethtool >/dev/null || return 0
  nsenter -t "$pid" -n ethtool -k kids0 2>/dev/null | grep -q '^tx-checksumming: off' && return 0
  nsenter -t "$pid" -n ethtool -K kids0 tx off >/dev/null 2>&1 \
    && log "transmit checksum offload turned off on kids0 (forwarded packets left it corrupted)"
}

while true; do
  PID=$(docker inspect -f '{{.State.Pid}}' "$CONTAINER" 2>/dev/null)
  if [ -z "${PID:-}" ] || [ "$PID" = 0 ]; then sleep 5; continue; fi
  keep_island_route
  pin_host_in_gateway "$PID"
  # Already inside the container? Only the offload setting to keep.
  if nsenter -t "$PID" -n ip link show kids0 >/dev/null 2>&1; then keep_kids0_checksums "$PID"; sleep 5; continue; fi
  if ! IF=$(host_iface_by_mac); then
    # The NIC is in neither the host nor the container. USB ethernet adapters
    # can vanish like this when a container namespace is destroyed (the device
    # does not always return to the default namespace). A driver-level reset
    # brings it straight back, which beats waiting for a human to replug it.
    # The path found by MAC is the interface (2-6.2:1.0); the reset goes to
    # the device above it (2-6.2), because de-authorising only the interface
    # was seen to leave the netdev missing while the device reset brought it
    # straight back.
    DEV="${USB_PATH%%:*}"
    if [ -n "${USB_PATH:-}" ] && [ -w "/sys/bus/usb/devices/$DEV/authorized" ]; then
      log "NIC missing from host AND container; resetting the USB adapter ($DEV)"
      echo 0 > "/sys/bus/usb/devices/$DEV/authorized" 2>/dev/null
      sleep 3
      echo 1 > "/sys/bus/usb/devices/$DEV/authorized" 2>/dev/null
      sleep 5
    fi
    sleep 5; continue
  fi
  log "handing $IF ($MAC) to container $CONTAINER (pid $PID) as kids0"
  ip link set "$IF" down 2>/dev/null
  if ip link set "$IF" netns "$PID" name kids0; then
    log "handover done; the container's entrypoint takes it from here"
    # AdGuard binds DHCP to kids0 by name at startup and does not retry, so
    # give it a fresh start now that the interface actually exists. Waits
    # briefly for the gateway to finish the segment guard + configure.
    ( sleep 20; docker restart genkan-adguard >/dev/null 2>&1 ) &
  else
    log "handover FAILED for $IF; retrying shortly"
  fi
  sleep 5
done
