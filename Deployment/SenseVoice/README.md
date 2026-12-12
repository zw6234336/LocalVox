# SenseVoiceSmall on DGX Spark

This folder runs `FunAudioLLM/SenseVoiceSmall` through FunASR's OpenAI-compatible endpoint. It is intended for the VoiceInput macOS app.

## Deploy on the Spark

From the repository root on the Mac:

```bash
rsync -az Deployment/SenseVoice/ spark:~/voiceinput-sensevoice/
ssh spark 'chmod +x ~/voiceinput-sensevoice/*.sh && SENSEVOICE_PIP_INDEX_URL=https://pypi.tuna.tsinghua.edu.cn/simple ~/voiceinput-sensevoice/bootstrap.sh'
ssh spark 'mkdir -p ~/.config/systemd/user && cp ~/voiceinput-sensevoice/voiceinput-sensevoice.service ~/.config/systemd/user/ && systemctl --user daemon-reload && systemctl --user enable --now voiceinput-sensevoice.service'
```

If the user-level service stops after logging out, enable lingering once on the Spark:

```bash
sudo loginctl enable-linger "$USER"
```

`SENSEVOICE_PIP_INDEX_URL` is optional. It selects a faster package mirror for this deployment; omit it when the default PyPI route is fast.

## Verify

The service listens on port 8000. On a Tailscale-connected Mac, a multipart request without a file should return a 400 or 422 validation error, which confirms that the endpoint is reachable:

```bash
curl -i -X POST http://<DGX_TAILSCALE_IP>:8000/v1/audio/transcriptions \
  -F model=sensevoice
```

## VoiceInput configuration

Choose `SenseVoice（自托管）` in VoiceInput Settings and enter:

```text
API URL: http://<DGX_TAILSCALE_IP>:8000/v1/audio/transcriptions
API Key: leave blank
Model: sensevoice
```

The connection stays inside the Tailscale tailnet. Restrict access with Tailscale ACLs; the FunASR endpoint itself does not authenticate requests.
