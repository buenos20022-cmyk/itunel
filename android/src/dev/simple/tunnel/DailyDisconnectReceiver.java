package dev.simple.tunnel;
import android.content.*;
public class DailyDisconnectReceiver extends BroadcastReceiver {
 @Override public void onReceive(Context c,Intent i){TunnelService s=TunnelService.instance;if(s!=null)s.expire(i.getLongExtra("deadline",0));}
}
