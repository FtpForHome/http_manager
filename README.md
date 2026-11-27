# HTTP Manager

Flutter companion app for the Android [HTTP Server](../http_server). It scans the local Wi-Fi subnet for a receiver, checks its status and battery, submits direct HTTP(S) download URLs, and tracks job progress and history. Low and high battery alerts are available when notifications are enabled.

## Connect

1. Install and open `http_server` on the receiving Android phone.
2. Connect both phones to the same private Wi-Fi network and start the HTTP server.
3. In HTTP Manager, tap **Scan Wi-Fi** or enter the receiver IP and port (`8080` or `8081`), then use username `http` and the Manager PIN shown by the server.
4. Paste a direct video or file URL, optionally set a filename, and submit the download.

The manager uses HTTP Basic authentication (`http` plus the six digit manager PIN) for `/api/status` and `/api/jobs`. Media browsing and streaming under `/files/` do not require a PIN. The server advertises itself as a UPnP/DLNA media server, so VLC on the TV can discover it under **Local Network**. HTTP is unencrypted; use a trusted local network. The receiving server handles remote downloads, so the manager can disconnect after a job is accepted.

## Download jobs

Job results are polled from `/api/jobs/{id}` and displayed in the app's history. The server downloads files into its selected folder and retains job records for up to 30 days. Only direct HTTP(S) URLs are supported; sites that require a login or streaming page extraction are not supported.
