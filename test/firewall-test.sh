#!/usr/bin/env bash
# Proves the firewall guarantees with real packets, without any hardware and
# without touching this machine's networking. Everything happens inside three
# throwaway network namespaces:
#
#   genkan-kid (a kid's device) --- genkan-gw (the Genkan box) --- genkan-net (internet)
#
# The gateway namespace loads the real config/nftables/kids.nft, so what is
# tested here is the file that ships. Run: sudo test/firewall-test.sh
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
# Debian and Ubuntu put nft in /usr/sbin. Arch puts it in /usr/bin and keeps
# /usr/sbin only as a compatibility symlink, and a distro that drops that
# symlink would fail here in a way that looks like a firewall bug rather
# than a missing binary. Ask the system where it is.
NFT="$(command -v nft || echo /usr/sbin/nft)"
# Fail loudly on a missing tool. A security suite that cannot run its probes
# must say so, not report green. Everything the probes need is checked here.
for _t in ip nft python3; do
  command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }
done
[ -x "$NFT" ] || { echo "nft not found. Install nftables."; exit 1; }
GW="ip netns exec genkan-gw"
KID="ip netns exec genkan-kid"
NET="ip netns exec genkan-net"
pass=0; fail=0

pids=""
cleanup(){
  # Kill the listeners first: they hold the namespaces open, and they inherit
  # stdout, so leaving them alive wedges anything piping this script's output.
  [ -z "$pids" ] || kill $pids 2>/dev/null
  for n in genkan-kid genkan-gw genkan-net; do ip netns del $n 2>/dev/null; done
}
trap cleanup EXIT
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
cleanup

# --- build the lab ---------------------------------------------------------
ip netns add genkan-gw; ip netns add genkan-kid; ip netns add genkan-net
ip link add kids0 type veth peer name k-eth0
ip link add wan0  type veth peer name n-eth0
ip link set kids0 netns genkan-gw;  ip link set k-eth0 netns genkan-kid
ip link set wan0  netns genkan-gw;  ip link set n-eth0 netns genkan-net

$GW  ip addr add 192.168.60.1/24 dev kids0
$GW  ip addr add 203.0.113.1/24  dev wan0
$KID ip addr add 192.168.60.50/24 dev k-eth0
$NET ip addr add 203.0.113.2/24   dev n-eth0
for ns in gw kid net; do ip netns exec genkan-$ns ip link set lo up; done
$GW ip link set kids0 up; $GW ip link set wan0 up
$KID ip link set k-eth0 up; $NET ip link set n-eth0 up
$KID ip route add default via 192.168.60.1
$NET ip route add default via 203.0.113.1
$GW sysctl -qw net.ipv4.ip_forward=1
# Stand-ins beyond the gateway: the main house LAN and a tailnet peer, both of
# which the island must never reach. On the far namespace, so they exercise the
# FORWARD isolation rule rather than the gateway's own input chain.
$NET ip addr add 192.168.1.10/24  dev n-eth0
$NET ip addr add 100.64.0.9/32  dev n-eth0
$GW  ip addr add 198.51.100.1/24   dev wan0   # a second the Genkan box address
# The gateway must be able to ROUTE to these, otherwise the packets die on an
# unreachable-network error and the isolation checks pass without the firewall
# ever seeing them. Give it the routes so the forward chain is what decides.
$GW  ip route add 192.168.1.0/24  dev wan0
$GW  ip route add 100.64.0.9/32 dev wan0
# Public resolvers, so we can prove a kid cannot escape our DNS. Bug-bounty
# levels 1 and 2: hardcode 8.8.8.8, or switch the browser to DoH.
$NET ip addr add 8.8.8.8/32 dev n-eth0
$NET ip addr add 1.1.1.1/32 dev n-eth0
$GW  ip route add 8.8.8.8/32 dev wan0
$GW  ip route add 1.1.1.1/32 dev wan0

$NFT --check -f "$R/config/nftables/kids.nft" || { echo "kids.nft does not parse"; exit 1; }
$GW $NFT -f "$R/config/nftables/kids.nft"
# .50 is a known, reserved device. .77 (used later) is a static-IP squatter.
$GW $NFT add element inet kids kids_known "{ 192.168.60.50 }"

# Listeners: a fake site out on the internet, and the Genkan box's own DNS + portal.
$NET python3 -c "
import socket,threading
def serve(p):
    s=socket.socket(); s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1)
    s.bind(('0.0.0.0',p)); s.listen(8)
    while True:
        c,_=s.accept(); c.sendall(b'FAR'); c.close()
# A bulk stream, for the slow lane. Nothing else uses 8080, so no other check
# can be changed by it being here.
def bulk(c):
    buf=b'x'*65536
    try:
        while True: c.sendall(buf)
    except Exception: pass
def bulkserve():
    s=socket.socket(); s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1)
    s.bind(('0.0.0.0',8080)); s.listen(8)
    while True:
        c,_=s.accept(); threading.Thread(target=bulk,args=(c,),daemon=True).start()
threading.Thread(target=bulkserve,daemon=True).start()
for p in (80,443,853): threading.Thread(target=serve,args=(p,),daemon=True).start()
import time; time.sleep(600)" >/dev/null 2>&1 &
pids="$pids $!"
$GW python3 -c "
import socket,threading
def serve(p):
    s=socket.socket(); s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1)
    s.bind(('0.0.0.0',p)); s.listen(8)
    while True:
        c,_=s.accept(); c.sendall(b'GATEWAY'); c.close()
for p in (53,80,8899): threading.Thread(target=serve,args=(p,),daemon=True).start()
import time; time.sleep(600)" >/dev/null 2>&1 &
pids="$pids $!"
sleep 1.5

# --- helpers ---------------------------------------------------------------
# TCP reachability without netcat, which a default Arch install does not have.
# The old probe's absence would have made every "wanted no" assertion below
# pass for the wrong reason, since a missing binary and a blocked port look
# identical to a shell. bash speaks TCP itself, so nothing can go missing.
reach(){ $KID timeout 2 bash -c "exec 3<>/dev/tcp/$1/$2" >/dev/null 2>&1; }   # 0 = reachable
# Who answered? A NAT redirect makes a connection to anywhere look successful,
# so identity, not reachability, is what proves the portal redirect.
who(){ $KID timeout 2 bash -c "exec 3<>/dev/tcp/$1/$2; head -c 8 <&3" 2>/dev/null; }
banner(){ # banner <description> <expected banner> <host> <port>
  local got; got=$(who "$3" "$4")
  if [ "$got" = "$2" ]; then pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"
  else fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s (wanted %s, got %s)\n' "$1" "$2" "${got:-nothing}"; fi; }
check(){ # check <description> <want: yes|no> <host> <port>
  local want="$2"; local got=no
  reach "$3" "$4" && got=yes
  if [ "$got" = "$want" ]; then pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"
  else fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s (wanted %s, got %s)\n' "$1" "$want" "$got"; fi; }

# HOW a connection fails, not just whether. `check ... no` passes just as
# happily on a silent drop as on an instant refusal, and the difference is the
# whole user experience: a refusal fails in milliseconds, silence makes the
# client retransmit for about two minutes. On 2026-09-05 a blocked child's
# every name resolved to the gateway, HTTPS to it fell through to the final
# drop, and the portal took MINUTES to open on a device with nothing else to
# do. Nothing in this suite could see it, because "unreachable" was all it
# asked. This asks how long the no took.
refused(){ # refused <description> <host> <port>: must fail, and fail FAST
  local t0 t1 ms
  t0=$(date +%s%N)
  $KID timeout 5 bash -c "exec 3<>/dev/tcp/$2/$3" >/dev/null 2>&1 && {
    fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s (it CONNECTED; it was supposed to be refused)\n' "$1"; return; }
  t1=$(date +%s%N); ms=$(( (t1 - t0) / 1000000 ))
  # A reset comes back in single-digit milliseconds on a local wire. A silent
  # drop cannot answer at all, so it can only ever hit the timeout.
  if [ "$ms" -lt 1000 ]; then pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s (refused in %sms)\n' "$1" "$ms"
  else fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s (took %sms: that is SILENCE, not a refusal)\n' "$1" "$ms"; fi; }

elem(){ # elem <description> <set> <address>: is the address in the nft set?
  if $GW $NFT list set inet kids "$2" 2>/dev/null | grep -q "$3"; then pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"
  else fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s (%s not in @%s)\n' "$1" "$3" "$2"; fi; }

# How fast, in kilobytes per second, the kid can pull from a bulk stream. This
# is what makes the slow lane testable at all: a policer does not change
# whether a connection works, only how much comes down it, so "reachable" can
# never prove or disprove it. 0 means the connection failed outright.
rate(){ # rate <host> <port> <seconds>
  $KID timeout $(( $3 + 4 )) python3 -c "
import socket,time,sys
try: s=socket.create_connection((sys.argv[1],int(sys.argv[2])),3)
except Exception: print(0); raise SystemExit
s.settimeout(1.0); t0=time.time(); n=0
while time.time()-t0 < float(sys.argv[3]):
    try: b=s.recv(65536)
    except socket.timeout: continue
    except Exception: break
    if not b: break
    n+=len(b)
try: s.close()
except Exception: pass
print(int(n/(time.time()-t0)/1024))
" "$1" "$2" "$3" 2>/dev/null || echo 0; }
# speed <description> <floor kB/s> <ceiling kB/s> <host> <port> <seconds>
# A window, not a number: the floor proves traffic still flows, the ceiling
# proves it is genuinely being held back. These namespaces are veth pairs, so
# unthrottled runs in the millions of kB/s and the two windows cannot overlap.
speed(){ local got; got=$(rate "$4" "$5" "$6"); got=${got:-0}
  if [ "$got" -ge "$2" ] && [ "$got" -le "$3" ]; then
    pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s (%s kB/s)\n' "$1" "$got"
  else
    fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s (wanted %s-%s kB/s, got %s)\n' "$1" "$2" "$3" "$got"
  fi; }

blockkid(){ $GW $NFT add element inet kids kids_block "{ 192.168.60.50 }"; }
unblockkid(){ $GW $NFT delete element inet kids kids_block "{ 192.168.60.50 }" 2>/dev/null; }
allow(){ $GW $NFT add element inet kids kids_allow "{ $1 }"; }
unallow(){ $GW $NFT flush set inet kids kids_allow; }

echo
echo "A kid who is ALLOWED online"
check "reaches the internet on :443"                 yes 203.0.113.2 443
banner "reaches the REAL site on :80, not the portal" FAR 203.0.113.2 80
check "reaches the DNS resolver on the Genkan box"          yes 192.168.60.1 53
check "cannot reach the main house LAN (isolation)"  no  192.168.1.10 80
check "cannot reach the tailnet (isolation)"         no  100.64.0.9 80
check "cannot reach the Genkan box's other addresses on :80" no 198.51.100.1 80
check "cannot reach the Genkan box's admin dashboard"       no  192.168.60.1 8899
check "cannot use DNS-over-TLS on :853"              no  203.0.113.2 853
banner "hardcoding 8.8.8.8 still lands on our resolver" GATEWAY 8.8.8.8 53
check "cannot reach Cloudflare DoH on 1.1.1.1:443"   no  1.1.1.1 443
check "cannot reach Google DoH on 8.8.8.8:443"       no  8.8.8.8 443

echo
echo "A kid who is CUT OFF (kidnet off / dinner / out of time)"
blockkid
check "loses the internet on :443"                   no  203.0.113.2 443
check "STILL reaches DNS (or the portal cannot name)" yes 192.168.60.1 53
check "STILL reaches the captive portal on :80"      yes 192.168.60.1 80
# The other half of the captive portal, and the one that was missing. A cut-off
# device has every name pointed at the gateway, so the browser tries HTTPS
# there constantly. We cannot serve a certificate for someone else's domain, so
# the only honest answer is an immediate no. Silence here is what made the
# portal unusable for the child it exists to serve.
refused "and is REFUSED on :443, not left hanging"       192.168.60.1 443
check "still cannot reach the main house LAN"        no  192.168.1.10 80
check "still cannot reach the admin dashboard"       no  192.168.60.1 8899
banner "gets the captive portal, not the real site, on :80" GATEWAY 203.0.113.2 80

echo
echo "The safety net: help lines survive the cut"
allow 203.0.113.2
check "reaches an always_allow address while cut off" yes 203.0.113.2 443
unallow
check "and a non-safety address is still blocked"     no 203.0.113.2 443

echo
echo "Back on"
unblockkid
check "internet returns"                              yes 203.0.113.2 443

echo
echo "The slow lane (Firewalla calls it 'disturb'; the point is the same)"
# A slow lane is not a block, and the difference is the whole feature: the
# video still plays, it just buffers, and the child drifts off on their own
# rather than coming to argue about a wall. So what is tested is throughput,
# not reachability. 203.0.113.2:8080 is a bulk stream on the far side.
#
# The numbers: the shipped rate is 32 kbytes/second with a 64 kbyte burst, so a
# 4 second pull should land somewhere near 48 kB/s. The window is deliberately
# generous at both ends, because what matters is the ORDER of magnitude: these
# are veth pairs and full speed here is millions of kB/s, so a throttled
# reading and an untouched one cannot be confused for each other.
SLOW_CEIL=800        # a throttled pull must be under this
FAST_FLOOR=2000      # an untouched pull must be over this
speed "full speed first, so the rest means something" "$FAST_FLOOR" 99999999 203.0.113.2 8080 3
$GW $NFT add element inet kids video_ips  "{ 203.0.113.2 }"
$GW $NFT add element inet kids slow_video "{ 192.168.60.50 }"
speed "a video address in the slow lane STILL PASSES TRAFFIC" 1 "$SLOW_CEIL" 203.0.113.2 8080 4
# The same address, still throttled, still a working connection: a slow lane
# must never look like a block to the kid or to their software.
check "and the connection itself still opens"        yes 203.0.113.2 8080
# Nothing else is touched. .3 is not in @video_ips, so it is a different
# category as far as the firewall is concerned and must run at full speed.
$NET ip addr add 203.0.113.3/24 dev n-eth0
speed "an address OUTSIDE the slow lane is unaffected" "$FAST_FLOOR" 99999999 203.0.113.3 8080 3
# THE ONE THAT MATTERS MOST. A child in trouble reaching a help line over a
# deliberately crippled connection would be the worst failure this project
# could have, so the safety net sits above every throttle rule in both
# directions. Proven here on an address that IS in the slow lane's category.
allow 203.0.113.2
speed "THE SAFETY NET IS NEVER SLOWED, even inside a throttled category" "$FAST_FLOOR" 99999999 203.0.113.2 8080 3
unallow
speed "and it goes back to a crawl once it is not a help line" 1 "$SLOW_CEIL" 203.0.113.2 8080 4
# The whole-device lane: the out-of-time slope, for a household that chose it.
$GW $NFT flush set inet kids slow_video
$GW $NFT add element inet kids slow_all "{ 192.168.60.50 }"
speed "the whole-device slow lane holds every destination down" 1 "$SLOW_CEIL" 203.0.113.3 8080 4
allow 203.0.113.3
speed "and the safety net is not slowed by that one either" "$FAST_FLOOR" 99999999 203.0.113.3 8080 3
unallow
# A device nobody has put in a slow lane is never policed, whatever anyone
# else's state is. The buckets are per device, not one for the household.
$GW $NFT flush set inet kids slow_all
$GW $NFT flush set inet kids video_ips
speed "out of the slow lane, full speed comes straight back" "$FAST_FLOOR" 99999999 203.0.113.2 8080 3
# Being cut off still means cut off. The slow lane is a third state, not a
# softening of the second one.
blockkid
check "a CUT OFF kid is still cut off, slow lane or not" no 203.0.113.2 8080
unblockkid

echo
echo "Tor and the darknet (the IP layer)"
# 203.0.113.9 stands in for a public Tor relay. In production @tor_nodes holds
# the ~7-8k addresses genkan-tor-sync fetches; the rules are the same either way.
$NET ip addr add 203.0.113.9/24 dev n-eth0
$GW $NFT add element inet kids tor_nodes "{ 203.0.113.9 }"
check "an online kid cannot reach a Tor relay"        no  203.0.113.9 443
elem  "the attempt is counted against the device"     tor_dev 192.168.60.50
# The precedence that matters most: the safety net sits ABOVE the Tor rules, so
# a help line sharing a CDN address with a relay is still reachable. A block
# that could silence 1737 would be a worse bug than missing Tor.
allow 203.0.113.9
check "SAFETY NET still wins over the Tor block"      yes 203.0.113.9 443
unallow
# An already-cut-off kid's attempt must still be counted: the alert is the
# point, and it must not depend on the kid being online at the time.
$GW $NFT flush set inet kids tor_dev
blockkid
check "a cut-off kid's relay attempt is still refused" no 203.0.113.9 443
elem  "and is still counted, so the alert still fires" tor_dev 192.168.60.50
unblockkid
$GW $NFT flush set inet kids tor_nodes
check "an address off the relay list is unaffected"   yes 203.0.113.9 443
check "and ordinary internet is untouched"            yes 203.0.113.2 443

echo
echo "Static-IP bypass (the headline 16yo dodge)"
# A device that sets an address we never reserved. Reachable at L2, forced DNS
# still works, but it is not in kids_known so it must get NO internet.
$KID ip addr add 192.168.60.77/24 dev k-eth0
check "known device (.50) still reaches the internet"  yes 203.0.113.2 443
$KID ip addr del 192.168.60.50/24 dev k-eth0 2>/dev/null
$KID ip route replace default via 192.168.60.1 src 192.168.60.77
check "UNKNOWN static IP (.77) gets NO internet"       no  203.0.113.2 443
banner "UNKNOWN static IP still lands on the portal :80" GATEWAY 203.0.113.2 80
allow 203.0.113.2
check "UNKNOWN static IP still reaches a help line"    yes 203.0.113.2 443
unallow
# restore. The .77 address has to GO, and the default route has to name .50 as
# its source, or everything after this still leaves as the unknown address and
# every later check fails for a reason that has nothing to do with what it is
# testing. That is the "passed for the wrong reason" trap in the other
# direction: failing for the wrong reason.
$KID ip addr add 192.168.60.50/24 dev k-eth0
$KID ip addr del 192.168.60.77/24 dev k-eth0 2>/dev/null
$KID ip route replace default via 192.168.60.1 src 192.168.60.50
check "the restore worked, so what follows tests what it says" yes 203.0.113.2 443

echo
echo "Unclaimed devices (a lease alone used to be full access)"
# A device with a lease but no owner. Before claim mode existed it passed
# @kids_known and got everything, which made a rotating phone MAC an accidental
# bypass. In the restricted lane it keeps DNS, the portal and the safety net,
# and loses the internet. The safety net rule sits ABOVE this one, and that
# ordering is the part worth testing: a child nobody has named yet must still
# be able to reach a help line.
$GW $NFT add element inet kids kids_unclaimed { 192.168.60.50 }
check "an unclaimed device gets NO ordinary internet"      no  203.0.113.2 443
banner "and its :80 still lands on the portal" GATEWAY 203.0.113.2 80
allow 203.0.113.2
check "and the safety net still wins over the restriction" yes 203.0.113.2 443
unallow
$GW $NFT delete element inet kids kids_unclaimed { 192.168.60.50 }
check "claiming it gives the internet straight back"       yes 203.0.113.2 443

echo
echo "Metering counts video coming down, not only what goes up"
# A video is megabytes arriving and a trickle of acknowledgements leaving. The
# counter used to see only the trickle, so the video budget charged a fraction
# of what was watched. Every byte pulled from a video address must now land on
# the device's counter.
$GW $NFT add element inet kids video_ips "{ 203.0.113.2 }"
$GW $NFT flush set inet kids video_dev
kbs=$(rate 203.0.113.2 8080 2); kbs=${kbs:-0}
got=$($GW $NFT -j list set inet kids video_dev | python3 -c "
import json,sys
for b in json.load(sys.stdin)['nftables']:
  s=b.get('set')
  if s:
    for e in s.get('elem',[]) or []:
      el=e.get('elem',e)
      if isinstance(el,dict) and el.get('val')=='192.168.60.50': print(el['counter']['bytes'])")
got=${got:-0}; pulled=$(( kbs * 2 * 1024 ))
if [ "$pulled" -gt 0 ] && [ "$got" -ge $(( pulled * 9 / 10 )) ]; then
  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "a video pulled down is counted ($((got/1048576)) MB counted, about $((pulled/1048576)) MB pulled)"
else
  fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "video download not counted (counter $got bytes, pulled about $pulled)"
fi
$GW $NFT flush set inet kids video_ips; $GW $NFT flush set inet kids video_dev

echo
echo "The camera hub: RTSP and ONVIF from the host to a named camera, nothing else in"
WORKDIR_UDP=$(mktemp); chmod 666 "$WORKDIR_UDP"
# The far side stands in for everything beyond the uplink. 172.18.0.1 plays
# the host (the hub), 172.18.0.2 another container on the same bridge, and
# 192.168.1.10 the house LAN. On the island, .50 is the named camera and .51 a
# device nobody named. Each TCP listener answers CAM; the UDP one on 5000
# writes down anything that arrives, because a datagram needs no reply to land.
$NET ip addr add 172.18.0.1/32 dev n-eth0; $NET ip addr add 172.18.0.2/32 dev n-eth0
$GW  ip route add 172.18.0.1/32 dev wan0;  $GW  ip route add 172.18.0.2/32 dev wan0
$KID ip addr add 192.168.60.51/24 dev k-eth0
$KID python3 -c "
import socket,threading
def serve(p):
    s=socket.socket(); s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1)
    s.bind(('0.0.0.0',p)); s.listen(8)
    while True:
        c,a=s.accept(); c.sendall(b'CAM'); c.close()
        if p == 554: open('$WORKDIR_UDP.peer','a').write(a[0]+'\\n')
for p in (554,2020,22): threading.Thread(target=serve,args=(p,),daemon=True).start()
def udp():
    u=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); u.bind(('0.0.0.0',5000))
    while True:
        d,a=u.recvfrom(64); open('$WORKDIR_UDP','a').write(a[0]+'\\n')
threading.Thread(target=udp,daemon=True).start()
import time; time.sleep(600)" >/dev/null 2>&1 &
pids="$pids $!"
sleep 1
dgram(){ $NET python3 -c "
import socket,sys
u=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); u.bind((sys.argv[1],0)); u.sendto(b'x',(sys.argv[2],5000))" "$1" "$2" 2>/dev/null; sleep 0.5; }
# from <source address> <island address> <port>: who answered, if anyone
from(){ $NET timeout 4 python3 -c "
import socket,sys
s=socket.socket(); s.settimeout(2); s.bind((sys.argv[1],0)); s.connect((sys.argv[2],int(sys.argv[3])))
print(s.recv(8).decode())" "$1" "$2" "$3" 2>/dev/null; }
into(){ # into <description> <wanted banner or nothing> <src> <dst> <port>
  local got; got=$(from "$3" "$4" "$5")
  if [ "$got" = "$2" ]; then pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"
  else fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s (wanted %s, got %s)\n' "$1" "${2:-nothing}" "${got:-nothing}"; fi; }
into "with no hub configured, the host cannot open RTSP to the camera"  ""    172.18.0.1 192.168.60.50 554
into "the house LAN cannot start a conversation into the island"       ""    192.168.1.10 192.168.60.50 22
dgram 192.168.1.10 192.168.60.51; dgram 172.18.0.2 192.168.60.51
[ ! -s "$WORKDIR_UDP" ] && { pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "not even a one-way datagram from private space lands on the island"; } \
  || { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "datagrams from private space reached the island: $(tr '\n' ' ' < "$WORKDIR_UDP")"; }
$GW $NFT add element inet kids hub_src  "{ 172.18.0.1 }"
$GW $NFT add element inet kids hub_cams "{ 192.168.60.50 }"
into "the hub reaches the named camera's RTSP (554), and the reply comes back" CAM 172.18.0.1 192.168.60.50 554
into "the hub reaches the named camera's ONVIF (2020)"                       CAM 172.18.0.1 192.168.60.50 2020
# A Tapo ignores a caller from outside its own subnet, so the camera must see
# the gateway's island address, never the host's.
[ "$(sort -u "$WORKDIR_UDP.peer" 2>/dev/null | tr '\n' ' ')" = "192.168.60.1 " ] \
  && { pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "the camera sees the hub's connection come from the gateway's own address"; } \
  || { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "the camera saw: $(tr '\n' ' ' < "$WORKDIR_UDP.peer" 2>/dev/null)"; }
into "the hub cannot reach any other port on the camera (22)"                ""  172.18.0.1 192.168.60.50 22
into "the hub cannot reach a device nobody named (.51:554)"                   ""  172.18.0.1 192.168.60.51 554
into "another container on the bridge cannot reach the camera's RTSP"        ""  172.18.0.2 192.168.60.50 554
into "the house LAN still cannot reach the camera's RTSP"                    ""  192.168.1.10 192.168.60.50 554
check "the camera cannot start a conversation to the hub's address"          no  172.18.0.1 443
check "the camera still reaches the internet"                                 yes 203.0.113.2 443
seen=$($GW $NFT -j list set inet kids hub_seen 2>/dev/null | python3 -c '
import sys, json
n = 0
for blk in json.load(sys.stdin).get("nftables", []):
    for e in (blk.get("set") or {}).get("elem", []) or []:
        el = e.get("elem", e) if isinstance(e, dict) else e
        if isinstance(el, dict) and el.get("val") == "192.168.60.50": n = (el.get("counter") or {}).get("packets", 0)
print(n)' 2>/dev/null)
[ "${seen:-0}" -ge 2 ] && { pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "every hub connection is counted against the camera ($seen)"; } \
  || { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "hub connections not counted (hub_seen says ${seen:-nothing})"; }
# The camera watch. By now the bridge container and the house LAN have both
# reached for the camera, the hub has tried port 22, and the camera has tried
# the hub's address and the internet. Each is written down, and the gateway's
# own camera_watch (run here from entrypoint.sh, with alert() printing instead
# of writing to a database) says so once, not every pass.
tuples(){ $GW $NFT -j list set inet kids "$1" 2>/dev/null | python3 -c '
import sys, json
for blk in json.load(sys.stdin).get("nftables", []):
    for e in (blk.get("set") or {}).get("elem", []) or []:
        el = e.get("elem", e) if isinstance(e, dict) else e
        if isinstance(el, dict) and isinstance(el.get("val"), dict): print(*el["val"]["concat"])' 2>/dev/null; }
watched(){ # watched <description> <set> <line>
  if tuples "$2" | grep -qxF "$3"; then pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"
  else fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s (%s holds: %s)\n' "$1" "$2" "$(tuples "$2" | tr '\n' ';')"; fi; }
watched "the bridge container reaching for the camera is written down" cam_probe "172.18.0.2 192.168.60.50 554"
watched "the house LAN reaching for the camera is written down"        cam_probe "192.168.1.10 192.168.60.50 554"
watched "the hub on a port it may not use is written down"            cam_probe "172.18.0.1 192.168.60.50 22"
watched "the camera reaching for the hub's address is written down"   cam_inward "192.168.60.50 172.18.0.1 443"
watched "where the camera talks out to is written down"               cam_out "192.168.60.50 203.0.113.2 443"
tuples cam_probe | grep -q ' 554$' && tuples cam_probe | grep -qE '^172\.18\.0\.1 [^ ]+ (554|2020)$' \
  && { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "the hub's own allowed RTSP was recorded as a probe"; } \
  || { pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "the hub's own RTSP and ONVIF are not recorded as probes"; }
CAMSEEN=$(mktemp); FNS=$(sed -n '/^pin_hub_neighbours(){/,/^# end of the camera watch/p' "$R/gateway/entrypoint.sh")
watchrun(){ $GW env CAM_ALERTED="$CAMSEEN" bash -c "alert(){ echo \"ALERT \$1 \$3: \$2\"; }; log(){ :; }; $FNS
camera_watch" 2>&1; }
# Four things to say (the bridge container, the house LAN, the hub on a
# forbidden port, the camera reaching in), all in one pass here.
w1=$(CAM_ALERTS_PER_PASS=10 watchrun); w2=$(watchrun)
# The same pass with a database that knows the camera's name: every alert
# says which camera, by the name a parent gave it, with its address.
wn=$($GW env CAM_ALERTED="$(mktemp)" CAM_ALERTS_PER_PASS=10 bash -c "alert(){ echo \"ALERT \$1 \$3: \$2\"; }; log(){ :; }; psql(){ echo 'Puppy cam'; }; timeout(){ shift; \"\$@\"; }; $FNS
camera_watch" 2>&1)
printf '%s\n' "$wn" | grep -q 'Camera watch: 192.168.1.10 tried to connect to the Puppy cam (192.168.60.50) on port 554' \
  && printf '%s\n' "$wn" | grep -q 'Camera watch: the Puppy cam (192.168.60.50) (or something using its address)' \
  && { pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "camera alerts name the camera as the parent named it, with its address"; } \
  || { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "camera alerts do not name the camera: $(printf '%s' "$wn" | head -c 300)"; }
printf '%s\n' "$w1" | grep -q 'ALERT urgent camera: Camera watch: 192.168.1.10 tried to connect to camera 192.168.60.50 on port 554' \
  && { pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "the gateway raises an urgent camera alert naming the house LAN address"; } \
  || { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "no alert for the house LAN probe: $(printf '%s' "$w1" | head -c 300)"; }
printf '%s\n' "$w1" | grep -q 'ALERT urgent camera: Camera watch: camera 192.168.60.50 (or something using its address) tried to start a connection to 172.18.0.1 on port 443' \
  && { pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "and an urgent one when the camera reaches inward"; } \
  || { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "no alert for the camera reaching inward"; }
printf '%s\n' "$w1" | grep -q 'ALERT warn camera: Camera watch: this machine (the camera hub.s address, 172.18.0.1) tried camera 192.168.60.50 on port 22' \
  && { pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "the hub on a forbidden port is a warning, not an alarm"; } \
  || { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "hub forbidden port alert: $(printf '%s' "$w1" | grep 'port 22' | head -c 200)"; }
[ -z "$w2" ] && { pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "and the next pass says nothing it has said today"; } \
  || { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "the second pass repeated: $(printf '%s' "$w2" | head -c 200)"; }
# Once a day means 24 hours from when it was said, not until midnight: the sets
# keep an entry a day from its last packet, so a date in the key used to say
# everything still in them a second time at UTC midnight.
w2b=$($GW env CAM_ALERTED="$CAMSEEN" CAM_NOW=$(( $(date +%s) + 13*3600 )) CAM_ALERTS_PER_PASS=10 bash -c "alert(){ echo \"ALERT \$1 \$3: \$2\"; }; log(){ :; }; $FNS
camera_watch" 2>&1)
w2c=$($GW env CAM_ALERTED="$CAMSEEN" CAM_NOW=$(( $(date +%s) + 25*3600 )) CAM_ALERTS_PER_PASS=10 bash -c "alert(){ echo \"ALERT \$1 \$3: \$2\"; }; log(){ :; }; $FNS
camera_watch" 2>&1)
[ -z "$w2b" ] && [ "$(printf '%s\n' "$w2c" | grep -c '^ALERT')" -ge 4 ] \
  && { pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "13 hours later (past midnight) it is still quiet; 25 hours later, still going on, it is said again"; } \
  || { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "the day: 13h '$(printf '%s' "$w2b" | head -c 120)' / 25h $(printf '%s\n' "$w2c" | grep -c '^ALERT') alerts"; }
# An alert the database did not take is not marked as said: the next pass
# tries it again.
DBDOWN=$(mktemp)
w2d=$($GW env CAM_ALERTED="$DBDOWN" CAM_ALERTS_PER_PASS=10 bash -c "alert(){ echo \"ALERT \$1 \$3: \$2\"; ALERT_RC=1; }; log(){ :; }; $FNS
camera_watch" 2>&1)
w2e=$($GW env CAM_ALERTED="$DBDOWN" CAM_ALERTS_PER_PASS=10 bash -c "alert(){ echo \"ALERT \$1 \$3: \$2\"; }; log(){ :; }; $FNS
camera_watch" 2>&1); rm -f "$DBDOWN"
[ "$(printf '%s\n' "$w2d" | grep -c '^ALERT')" -ge 1 ] && [ "$(printf '%s\n' "$w2e" | grep -c '^ALERT')" = "$(printf '%s\n' "$w2d" | grep -c '^ALERT')" ] \
  && { pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "an alert the database refused is tried again next pass, not lost"; } \
  || { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "refused alerts: $(printf '%s\n' "$w2d" | grep -c '^ALERT') then $(printf '%s\n' "$w2e" | grep -c '^ALERT')"; }
# The camera's own app reaching for a phone on the house wifi (small UDP to a
# high port, what the Tapo app does) is recorded apart and not alerted; UDP to
# a low service port still is.
: > "$CAMSEEN"; $GW $NFT flush set inet kids cam_inward; $GW $NFT flush set inet kids cam_probe
$KID python3 -c "
import socket
u=socket.socket(socket.AF_INET,socket.SOCK_DGRAM)
u.sendto(b'x',('192.168.1.10',52591)); u.sendto(b'x',('192.168.1.10',161))" 2>/dev/null; sleep 0.5
watched "the camera's UDP to a phone's high port is recorded as an app's direct attempt" cam_p2p "192.168.60.50 192.168.1.10 52591"
watched "its UDP to a low service port is recorded as reaching inward" cam_inward "192.168.60.50 192.168.1.10 161"
w4=$(CAM_ALERTS_PER_PASS=10 watchrun)
case "$w4" in *"52591"*) fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "the app's direct attempt raised an alert";;
  *"on port 161"*) pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "only the low-port knock is alerted, not the app's direct attempt";;
  *) fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "p2p/inward alerts: $(printf '%s' "$w4" | head -c 200)";; esac
# TCP to that same phone is still the camera knocking, and still alerted.
: > "$CAMSEEN"; $GW $NFT flush set inet kids cam_inward
echo "add element inet kids cam_inward { 192.168.60.50 . 192.168.1.10 . 8080 }" | $GW $NFT -f -
case "$(CAM_ALERTS_PER_PASS=10 watchrun)" in *"tried to start a connection to 192.168.1.10 on port 8080"*) pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "TCP from the camera to that same phone is still alerted";;
  *) fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "TCP to the phone was not alerted";; esac
# The app's direct attempt reaches one or two machines. High-port UDP to five
# different ones is a scan dressed as it: one alert, naming how many.
: > "$CAMSEEN"; $GW $NFT flush set inet kids cam_inward; $GW $NFT flush set inet kids cam_p2p
for h in 11 12 13; do echo "add element inet kids cam_p2p { 192.168.60.50 . 192.168.1.$h . 5${h}00 }"; done | $GW $NFT -f -
echo "add element inet kids cam_p2p { 192.168.60.50 . 192.168.1.11 . 51200 }" | $GW $NFT -f -
w5=$(CAM_ALERTS_PER_PASS=10 watchrun)
[ -z "$w5" ] && { pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "three machines (one on two ports) by high-port UDP: no alert"; } \
  || { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "three p2p peers alerted: $(printf '%s' "$w5" | head -c 200)"; }
for h in 14 15; do echo "add element inet kids cam_p2p { 192.168.60.50 . 192.168.1.$h . 5${h}00 }"; done | $GW $NFT -f -
w6=$(CAM_ALERTS_PER_PASS=10 watchrun); w7=$(CAM_ALERTS_PER_PASS=10 watchrun)
[ "$(printf '%s\n' "$w6" | grep -c '^ALERT')" = 1 ] && printf '%s' "$w6" | grep -q 'ALERT urgent camera: Camera watch: camera 192.168.60.50 (or something using its address) sent UDP to 5 different machines' && [ -z "$w7" ] \
  && { pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "five different machines: one urgent alert counting them, said once"; } \
  || { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "p2p scan: $(printf '%s' "$w6" | head -c 200) / again: $(printf '%s' "$w7" | head -c 80) / set: $(tuples cam_p2p | tr '\n' ';')"; }
$GW $NFT flush set inet kids cam_p2p
# One machine, many ports: the app uses a handful a day; a sweep of one
# machine's high ports is a scan, even though it is one "peer".
: > "$CAMSEEN"
for p in $(seq 50000 50029); do echo "add element inet kids cam_p2p { 192.168.60.50 . 192.168.1.20 . $p }"; done | $GW $NFT -f -
w8=$(CAM_ALERTS_PER_PASS=10 watchrun)
for p in $(seq 50030 50099); do echo "add element inet kids cam_p2p { 192.168.60.50 . 192.168.1.20 . $p }"; done | $GW $NFT -f -
w9=$(CAM_ALERTS_PER_PASS=10 watchrun)
[ -z "$w8" ] && [ "$(printf '%s\n' "$w9" | grep -c '^ALERT')" = 1 ] && printf '%s' "$w9" | grep -q 'sent UDP to 100 different ports on 192.168.1.20' \
  && { pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "30 ports on one machine is quiet; 100 is one urgent alert, a scan of that machine"; } \
  || { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "port sweep: 30 '$(printf '%s' "$w8" | head -c 100)' / 100 '$(printf '%s' "$w9" | head -c 160)'"; }
$GW $NFT flush set inet kids cam_p2p

# A child takes the camera's address and scans the house network: three
# hundred tuples. One alert for it, not three hundred, and the pass is quick.
: > "$CAMSEEN"; $GW $NFT flush set inet kids cam_inward; $GW $NFT flush set inet kids cam_probe
for p in $(seq 1000 1299); do echo "add element inet kids cam_inward { 192.168.60.50 . 172.18.0.9 . $p }"; done | $GW $NFT -f -
t0=$(date +%s%N); w3=$(CAM_ALERTS_PER_PASS=3 watchrun); ms=$(( ($(date +%s%N) - t0) / 1000000 ))
n3=$(printf '%s\n' "$w3" | grep -c '^ALERT')
[ "$n3" = 1 ] && printf '%s' "$w3" | grep -q '300 places inside your own networks' \
  && { pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "a scan from the camera's address is one alert counting 300 places, not 300 alerts (${ms} ms)"; } \
  || { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "scan: $n3 alerts: $(printf '%s' "$w3" | head -c 200)"; }
# And the per-pass cap: three new sources at once, a budget of two.
: > "$CAMSEEN"; $GW $NFT flush set inet kids cam_inward; $GW $NFT flush set inet kids cam_probe
for s in 21 22 23; do echo "add element inet kids cam_probe { 192.168.1.$s . 192.168.60.50 . 554 }"; done | $GW $NFT -f -
a=$(CAM_ALERTS_PER_PASS=2 watchrun | grep -c '^ALERT'); b=$(CAM_ALERTS_PER_PASS=2 watchrun | grep -c '^ALERT'); c=$(CAM_ALERTS_PER_PASS=2 watchrun | grep -c '^ALERT')
[ "$a$b$c" = 210 ] && { pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "at most the budget a pass; the rest wait their turn and nothing repeats"; } \
  || { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "per-pass budget: $a then $b then $c alerts"; }
# Pinning: a hub camera's address is tied to its MAC; one that stops being a
# hub camera is let go.
KMAC=$($KID cat /sys/class/net/k-eth0/address); PINS=$(mktemp)
$GW env HUB_PINS="$PINS" bash -c "log(){ :; }; $FNS
pin_hub_neighbours <<<'192.168.60.50 $KMAC'"
$GW ip neigh show 192.168.60.50 dev kids0 | grep -q "lladdr $KMAC PERMANENT" \
  && { pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "the camera's address is pinned to its own MAC"; } \
  || { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "pin: $($GW ip neigh show 192.168.60.50 dev kids0)"; }
$GW env HUB_PINS="$PINS" bash -c "log(){ :; }; $FNS
pin_hub_neighbours <<<''"
$GW ip neigh show 192.168.60.50 dev kids0 | grep -q PERMANENT \
  && { fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "a camera no longer named stayed pinned"; } \
  || { pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "and unpinned when it is no longer a hub camera"; }
rm -f "$CAMSEEN" "$PINS"
$GW $NFT flush set inet kids hub_cams
into "un-naming the camera closes it again" "" 172.18.0.1 192.168.60.50 554
$GW $NFT flush set inet kids hub_src
rm -f "$WORKDIR_UDP" "$WORKDIR_UDP.peer"

echo
printf 'passed %d, failed %d\n' "$pass" "$fail"
[ "$fail" = 0 ]
