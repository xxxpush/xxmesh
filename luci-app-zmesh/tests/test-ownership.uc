
function is_wireless_bridge_port(port) { return port == 'phy1-ap0'; }
function shell_quote(s) { return s; }
function popen(cmd, mode) {
	return { read: () => 'Station 02:11:22:33:44:55 (on phy1-ap0)\n\tinactive time:\t50350 ms\n\tconnected time:\t72 seconds\n', close: () => true };
}
/* Run from luci-app-zmesh with ucode tests/test-ownership.uc. */
const src = require('fs').readfile('root/usr/share/rpcd/ucode/luci.zmesh');
const start = index(src, 'function prefer_remote_wifi(');
const end = index(src, 'function build_topology_nodes(');
assert(start > 0 && end > start);
const functions = loadstring('return function(popen, shell_quote, is_wireless_bridge_port) {\n' +
	substr(src, start, end-start) + '\nreturn [station_activity, prefer_remote_wifi]; };')();
const pair = functions(popen, shell_quote, is_wireless_bridge_port);
const station_activity = pair[0];
const prefer_remote_wifi = pair[1];

const old = station_activity('phy1-ap0', {})['02:11:22:33:44:55'];
const wifi = { conn_type: 'wifi' };
assert(prefer_remote_wifi(old, wifi, 'lan1', 'lan1', 1000));
assert(!prefer_remote_wifi({ connected: 2, idle: 5500 }, wifi, 'lan1', 'lan1', 0));
assert(!prefer_remote_wifi({ connected: 60, idle: 5 }, wifi, 'lan1', 'lan1', 0));
assert(!prefer_remote_wifi(old, wifi, 'lan2', 'lan1', 0));
assert(!prefer_remote_wifi(old, wifi, 'phy1-ap0', 'phy1-ap0', 0));
assert(!prefer_remote_wifi(old, wifi, 'lan1', 'lan1', 8000));
assert(!prefer_remote_wifi(old, wifi, 'lan1', 'lan1', -1000));
assert(!prefer_remote_wifi(old, null, 'lan1', 'lan1', 0));
assert(!prefer_remote_wifi(null, wifi, 'lan1', 'lan1', 0));
assert(!prefer_remote_wifi(old, { conn_type: 'wired' }, 'lan1', 'lan1', 0));
print('10 ownership checks passed\n');
