# RTMP Restream Bridge for Restricted Networks (Twitch & Kick & YouTube)

This guide walks you through setting up a lightweight Docker RTMP restream bridge using Nginx on Runflare. It routes a single OBS stream to Twitch, Kick (RTMPS), and YouTube with zero transcoding, bypassing strict national firewalls or Layer 7 web proxies by using direct TCP connections.

> **Note:** Kick only accepts RTMPS (RTMP over TLS) on port 443, and its plain port 1935 does not speak RTMP. Nginx's RTMP module cannot push RTMPS directly, so when Kick is enabled the container runs a small FFmpeg relay: it pulls the stream from the local Nginx server and republishes it to Kick over RTMPS using stream copy (`-c copy`), so nothing is re-encoded. No stunnel is used.
>
> Before changing `nginx.conf` or `kick.sh`, read [`TESTING.md`](TESTING.md). It lists what has been verified locally, what cannot be tested without a VPN, and the fixes that must not be undone.

---

## 1. Create a Runflare Project

First, you need to set up the foundational project in your Runflare account.

1. **Login or Register** to your [Runflare account](https://portal.runflare.com/).
2. Click on **Create Project (ایجاد پروژه)**.
3. Select any domain name you prefer.
4. **Select a Datacenter**: For the best unthrottled connection from inside the country, it is highly recommended to select an Iranian datacenter. Choose **Pishgaman IRAN (پیشگامان ایران)**.
5. **Select Resources**: The minimum resources are perfectly fine for this step.
6. Click to finalize and create the project.

---

## 2. Create the Docker Service

Next, we will create the container environment that will run the restream bridge.

1. Go to the **Services (سرویس ها)** section of your new project and click **Create (+ ایجاد)**.
2. Enter a **Service Name** of your choice.
3. In **Structure**, select **Docker**.
4. **Expose Port**: Enter `8000` (this is the port our Nginx server listens on).
5. **Select Resources**: You can drag the sliders to the maximum available for your project, as we won't be adding any other services here.
6. Click to create the service.

---

## 3. Deploy the Source Code

Now we need to deploy the actual bridge code to the service you just created. The code is hosted at `https://github.com/khiar-shoor/restream.git`. 

Go to the **New Deployment (استقرار جدید)** section. You can deploy using either of these two methods:

### Option A: ZIP Upload (Recommended)
1. Download the project as a `.zip` file from the GitHub repository.
2. Drag and drop, or upload the ZIP file directly into the deployment area.
3. Start the deployment.

### Option B: Direct GitHub Link
1. Select **Git**.
2. Choose **Classic GitHub (گیت هاب کلاسیک)**.
3. Enter the repository URL: `https://github.com/khiar-shoor/restream.git`
4. Set the **Branch** to `main`.
5. Leave the Token field completely blank.
6. Select the last commit from the bottom of the page.
7. Start the deployment.



---

## 4. Environment Variables Configuration

To keep your stream keys secure, we use Environment Variables. The bridge will read these automatically.

1. Look for the **Environment Variables (متغیرهای محیطی)** section in the right-side pane of your deployed app.
2. Add the following variables:
   * **`TWITCH_KEY`**: Your secret Twitch stream key (found in your Twitch Creator Dashboard).
   * **`KICK_KEY`**: Your secret Kick stream key (found in your Kick Creator Dashboard).
   * **`YOUTUBE_KEY`**: Your secret YouTube stream key (found in your YouTube Live Control Room).
   * **`PLATFORMS`**: Controls which platforms you are broadcasting to.
     * Set this to **`twitch, kick, youtube`** to stream to all three.
     * Set it to any combination like **`youtube, kick`** to stream to specific ones.
     * (If left empty, it defaults to all three).
   * **`OBS_STREAM_KEY`** *(Optional but Recommended)*: This acts as a password to secure your custom server so random people cannot stream to your channels.
     * Type a secure password here (e.g., **`MySecretPassword123`**). Avoid spaces or special characters.
     * If you leave this blank, your server will be "open" and accept a stream from anyone who knows your port number.

Make sure to save your environment variables and let the container restart to apply the changes.

*Note: You do not need to manually restart any containers. Whenever you update or change an environment variable (like switching platforms), Runflare automatically restarts the container. Just wait a few moments for the new deployment to finish before starting your stream in OBS.*

![img.png](screenshots/environment_variables.png)

---

## 5. Network Configuration (Crucial Step)

Cloud providers like Runflare route standard traffic through a "Layer 7 Proxy" (an HTTP/HTTPS web bouncer). RTMP is raw TCP video data, NOT website data, so the default web proxy will drop your stream instantly. 

You must bypass the web proxy by using a **NodePort** connection.

1. Look for the **Networks (شبکه ها)** section in the right-side pane of your deployed app.
2. If there is a default web proxy (e.g., `Type: ClusterIP`, `Port: http:80 -> 8000`), **ignore it or leave it as is**. Do not use its provided `.runflare.run` domain for OBS.
3. Click to **Add Network (افزودن شبکه)**.
4. Set the **Type (نوع)** to **`NodePort`**.
5. Set the **Target Port (تارگت پورت)** to **`8000`**.
6. Click **Add (افزودن)**.
7. Runflare will now generate a direct routing address and a specific external port under the **Remote Access (دسترسی از راه دور)** column (e.g., `remote-pishgaman.runflare.com:30769`). Copy this entire string.

![img.png](screenshots/networks.png)

---

## 6. OBS Studio Setup

Now that your server is running and your direct NodePort is open, configure OBS to send your single stream to the bridge.

1. Open **OBS Studio** and go to **Settings > Stream**.
2. **Service**: Select **Custom**.
3. **Server**: Enter your Runflare NodePort address followed by **`/live`**.
   * *Example:* `rtmp://remote-pishgaman.runflare.com:30769/live` (Make sure to replace 30769 with your actual 5-digit port).
4. **Stream Key**:
   * If you set an **`OBS_STREAM_KEY`** in your Runflare environment variables, enter that exact password here.
   * If you left it blank in Runflare, you can type anything here (like `test`) or leave it blank—it won't matter.
5. Click **Apply**, then hit **Start Streaming**.

Your stream will now hit your custom Nginx server and automatically branch out to your selected platforms!

![img.png](screenshots/obs.png)

---

## 🧰 Troubleshooting

* **OBS says "Failed to connect to server"**
  * Re-check the NodePort address and external port in Runflare after every redeploy — the external port can change.
  * Make sure you created a **new deployment** (rebuild), not just restarted the old container.
* **Kick starts ~20–25 seconds after OBS**
  * Startup only, not ongoing delay. Twitch/YouTube start immediately. Details in `TESTING.md`.
* **Kick is not receiving the stream**
  * The container writes Nginx and FFmpeg logs to the service output. Open the service logs in Runflare and look for `[restream]`, `exec: starting`, or FFmpeg errors.
  * Verify `KICK_KEY` is set and that `PLATFORMS` includes `kick`.
  * When a stream starts you should see `[kick] relay starting` followed by an FFmpeg `Output #0, flv, to 'rtmps://...'` block. If you only see `[kick] missing stream name or KICK_KEY`, the key did not reach the container.
  * Kick needs a few seconds to accept the RTMPS publish. If FFmpeg prints `Server error` or a TLS error, wait for the automatic retry, or restart the stream in OBS.
* **The stream is audio-only on Kick**
  * In the service log, the relay's `Input #0` block will list only `Audio` and no `Video`.
  * In OBS, set **Settings > Output > Streaming > Video Encoder** to **H.264** (x264 or a hardware H.264 encoder). HEVC/AV1 is not supported by nginx-rtmp and its video is dropped.
  * Set **Keyframe Interval** to **2 seconds**. A long interval means the relay waits a long time for a keyframe (or never gets one).
* **Nothing is listening on port 8000**
  * The logs will show an `[emerg]` line if Nginx failed to start. Share that line to debug the configuration.

---

## 🛑 Stopping & Starting Your Service (Cost Saving)

To avoid incurring charges while you are not actively streaming, you can easily pause your Runflare service.

### When you finish your stream:
* Go to your **Runflare Dashboard**.
* Navigate to the **Projects** section and select your project.
* Click the **Stop** button (⏻) to halt the service. It will no longer cost you money while paused.

### When you are ready to stream again:
* Return to the same project section in the dashboard.
* Click the **Start** button (▷).
* Wait just a few seconds for the service to boot up, and you are good to go!
