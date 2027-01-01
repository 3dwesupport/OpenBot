package org.openbot.app.robot.env;

import static timber.log.Timber.d;
import static timber.log.Timber.e;
import static timber.log.Timber.i;

import android.annotation.SuppressLint;
import android.app.Activity;
import android.content.Context;
import android.net.nsd.NsdManager;
import android.net.nsd.NsdServiceInfo;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;
import java.io.BufferedInputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.ArrayDeque;
import java.util.Deque;
import java.util.Scanner;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import org.openbot.app.robot.utils.ConnectionUtils;
import timber.log.Timber;

public class NetworkServiceConnection implements ILocalConnection {

  private static final String TAG = "NetworkServiceConn";
  private Context context;

  private String SERVICE_NAME_CONTROLLER = "OPEN_BOT_CONTROLLER";
  private String SERVICE_TYPE = "_openbot._tcp.";
  private static final String HEARTBEAT = "{\"heartbeat\":true}";

  private NsdManager mNsdManager;
  private IDataReceived dataReceivedCallback;
  private volatile SocketHandler socketHandler;
  private volatile boolean stopped = true;
  private static final int CONNECT_TIMEOUT_MS = 5000;
  private static final long HEARTBEAT_INTERVAL_MS = 2000;
  private static final int HEARTBEAT_TIMEOUT_MS = 8000;
  private static final long RETRY_DELAY_MS = 2000;
  // Searches again if nothing happened for this long, e.g. after the phone changed Wi-Fi.
  private static final long SEARCH_TIMEOUT_MS = 15000;
  private final Handler retryHandler = new Handler(Looper.getMainLooper());
  private final Runnable retryRunnable = this::runConnection;

  // Services found but not tried yet, e.g. an old name still cached by the network.
  private final Deque<NsdServiceInfo> foundServices = new ArrayDeque<>();
  private boolean connecting = false;
  // Incremented for every new search, so late results of an older one are ignored.
  private volatile int searchId = 0;

  @Override
  public void init(Context context) {
    // The app context keeps the same manager when the activity is recreated.
    mNsdManager =
        (NsdManager) context.getApplicationContext().getSystemService(Context.NSD_SERVICE);
  }

  @Override
  public void setDataCallback(IDataReceived dataCallback) {
    this.dataReceivedCallback = dataCallback;
  }

  @Override
  public void connect(Context context) {
    this.context = context;
    start();
    runConnection();
  }

  @Override
  public void disconnect(Context context) {
    stop();
    stopDiscovery();
    SocketHandler handler = socketHandler;
    if (handler != null) {
      handler.close();
    }
  }

  @Override
  public void stop() {
    stopped = true;
    retryHandler.removeCallbacks(retryRunnable);
    BotToControllerEventBus.emitEvent(ConnectionUtils.createStatus("CONNECTION_ACTIVE", false));
  }

  @Override
  public void start() {

    stopped = false;
    BotToControllerEventBus.emitEvent(ConnectionUtils.createStatus("CONNECTION_ACTIVE", true));
  }

  @Override
  public boolean isVideoCapable() {
    return true;
  }

  @Override
  public boolean isConnected() {
    SocketHandler handler = socketHandler;
    return handler != null && handler.isConnected();
  }

  @Override
  public void sendMessage(String message) {
    SocketHandler handler = socketHandler;
    if (handler != null) {
      handler.put(message);
    }
  }
  // end of interface

  private NsdManager.DiscoveryListener mDiscoveryListener = null;

  private void runConnection() {
    if (stopped || isConnected()) {
      return;
    }
    // A new discovery reports services that were already found before.
    stopDiscovery();
    int search;
    synchronized (foundServices) {
      foundServices.clear();
      connecting = false;
      search = ++searchId;
    }
    retryHandler.removeCallbacks(retryRunnable);
    retryHandler.postDelayed(retryRunnable, SEARCH_TIMEOUT_MS);
    try {
      mDiscoveryListener = createDiscoveryListener(search);
      mNsdManager.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, mDiscoveryListener);
    } catch (IllegalArgumentException e) {
      Log.d(TAG, "runConnection: Already discovering: " + e);
      scheduleRetry();
    }
  }

  private void stopDiscovery() {
    if (mDiscoveryListener == null) {
      return;
    }
    try {
      mNsdManager.stopServiceDiscovery(mDiscoveryListener);
    } catch (IllegalArgumentException | ArrayIndexOutOfBoundsException e) {
      // Some Android versions throw the index exception when the search is not running.
      Log.d(TAG, "stopDiscovery: Not discovering: " + e);
    }
    mDiscoveryListener = null;
  }

  private void scheduleRetry() {
    if (stopped) {
      return;
    }
    retryHandler.removeCallbacks(retryRunnable);
    retryHandler.postDelayed(retryRunnable, RETRY_DELAY_MS);
  }

  // Tries the found services one at a time.
  private void connectToNextService(int search) {
    NsdServiceInfo service;
    synchronized (foundServices) {
      if (search != searchId || stopped || connecting || isConnected()) {
        return;
      }
      service = foundServices.poll();
      if (service == null) {
        return;
      }
      connecting = true;
    }
    try {
      mNsdManager.resolveService(service, createResolveListener(search));
    } catch (IllegalArgumentException e) {
      Log.d(TAG, "Got exception: " + e);
      onConnectFailed(search);
    }
  }

  private void onConnectFailed(int search) {
    boolean noneLeft;
    synchronized (foundServices) {
      if (search != searchId) {
        return;
      }
      connecting = false;
      noneLeft = foundServices.isEmpty();
    }
    if (noneLeft) {
      scheduleRetry();
    } else {
      connectToNextService(search);
    }
  }

  private NsdManager.DiscoveryListener createDiscoveryListener(int search) {
    return new NsdManager.DiscoveryListener() {
      // Called as soon as service discovery begins.
      @Override
      public void onDiscoveryStarted(String regType) {
        d("Service discovery started");
      }

      @Override
      public void onServiceFound(NsdServiceInfo service) {
        // A service was found! Do something with it.
        d("Service discovery success : %s", service);
        d("Host = %s", service.getServiceName());
        d("port = %s", String.valueOf(service.getPort()));

        // The network adds a number to the name if it is already taken: "OPEN_BOT_CONTROLLER (2)"
        if (service.getServiceName().startsWith(SERVICE_NAME_CONTROLLER)) {
          synchronized (foundServices) {
            if (search != searchId) {
              return;
            }
            foundServices.add(service);
          }
          connectToNextService(search);
        }
      }

      @Override
      public void onServiceLost(NsdServiceInfo service) {
        // There is no need to disconnect here if this DNS service is no longer active.
        // This is only used for initial connection, but we are already connected.
      }

      @Override
      public void onDiscoveryStopped(String serviceType) {
        i("Discovery stopped: %s", serviceType);
      }

      @SuppressLint("TimberArgCount")
      @Override
      public void onStartDiscoveryFailed(String serviceType, int errorCode) {
        e(TAG, "Discovery failed: Error code: %s", errorCode);
        // The failed listener is already unregistered; try again after a short pause
        scheduleRetry();
      }

      @Override
      public void onStopDiscoveryFailed(String serviceType, int errorCode) {
        e("Discovery failed: Error code:%s", errorCode);
      }
    };
  }

  // Android allows only one use of a listener at a time, so every resolve gets a new one.
  private NsdManager.ResolveListener createResolveListener(int search) {
    return new NsdManager.ResolveListener() {

      @Override
      public void onResolveFailed(NsdServiceInfo serviceInfo, int errorCode) {
        // Called when the resolve fails. Use the error code to debug.
        Timber.e("Resolve failed %s, service = %s", errorCode, serviceInfo);
        onConnectFailed(search);
      }

      @Override
      public void onServiceResolved(NsdServiceInfo serviceInfo) {
        Timber.d("Resolve Succeeded. %s", serviceInfo);
        InetAddress host = serviceInfo.getHost();
        int port = serviceInfo.getPort();
        new Thread(() -> openConnection(search, host, port), "Receiver Thread").start();
      }
    };
  }

  private void openConnection(int search, InetAddress host, int port) {
    if (search != searchId) {
      return;
    }
    Socket socket = new Socket();
    SocketHandler handler;
    try {
      socket.connect(new InetSocketAddress(host, port), CONNECT_TIMEOUT_MS);
      handler = new SocketHandler(socket);
    } catch (IOException | IllegalArgumentException e) {
      Timber.d("Could not get a connection: %s", e.toString());
      closeQuietly(socket);
      onConnectFailed(search);
      return;
    }

    synchronized (foundServices) {
      if (search != searchId) {
        closeQuietly(socket);
        return;
      }
      connecting = false;
      if (stopped) {
        closeQuietly(socket);
        return;
      }
      socketHandler = handler;
    }
    handler.start();
    // Only now can messages reach the controller, so tell both sides it is connected.
    BotToControllerEventBus.emitEvent(ConnectionUtils.createStatus("CONNECTION_ACTIVE", true));
    emitOnUiThread("{command: \"CONNECTED\"}");
  }

  private void emitOnUiThread(String event) {
    ((Activity) context).runOnUiThread(() -> ControllerToBotEventBus.emitEvent(event));
  }

  private static void closeQuietly(Socket socket) {
    try {
      socket.close();
    } catch (IOException e) {
      Log.d(TAG, "Could not close the socket: " + e);
    }
  }

  /** One connection to the controller. Every connection has its own queue and threads. */
  class SocketHandler {
    private final BlockingQueue<String> messageQueue = new LinkedBlockingQueue<>();
    private final Socket client;
    private final Scanner reader;
    private final OutputStream writer;
    private final AtomicBoolean closed = new AtomicBoolean(false);
    private Thread senderThread;

    SocketHandler(Socket client) throws IOException {
      this.client = client;
      reader = new Scanner(new BufferedInputStream(client.getInputStream()), "UTF-8");
      writer = client.getOutputStream();
    }

    boolean isConnected() {
      return !closed.get();
    }

    void start() {
      senderThread = new Thread(this::runSender, "startSender Thread");
      senderThread.start();
      new Thread(this::runReceiver, "startReceiver Thread").start();
    }

    private void runReceiver() {
      try {
        while (true) {
          String msg = reader.nextLine().trim();
          if (msg.contains("\"heartbeat\"")) {
            // Older controllers send no heartbeat, so silence only counts after the first one.
            client.setSoTimeout(HEARTBEAT_TIMEOUT_MS);
            continue;
          }
          if (!stopped) {
            ((Activity) context).runOnUiThread(() -> dataReceivedCallback.dataReceived(msg));
          }
        }
      } catch (Exception e) {
        close();
      }
    }

    void put(String message) {
      messageQueue.offer(message);
    }

    private void runSender() {
      try {
        while (!closed.get()) {
          String message = messageQueue.poll(HEARTBEAT_INTERVAL_MS, TimeUnit.MILLISECONDS);
          if (message == null) {
            message = HEARTBEAT;
          }
          writer.write((message + "\n").getBytes(StandardCharsets.UTF_8));
        }
      } catch (InterruptedException | IOException e) {
        Log.d(TAG, "runSender got exception: " + e);
        close();
      }
    }

    void close() {
      if (!closed.compareAndSet(false, true)) {
        return;
      }
      closeQuietly(client);
      senderThread.interrupt();
      // In another control mode this must not stop its driving or video.
      if (!stopped) {
        emitOnUiThread("{command: \"DISCONNECTED\"}");
        scheduleRetry();
      }
    }
  }
}
