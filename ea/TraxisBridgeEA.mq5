#property copyright "Traxis"
#property version   "0.100"
#property strict
#property description "Traxis MT5 Bridge EA"
#property description "MVP bridge for handshake and raw MT5 event forwarding."

input string ApiBaseUrl = "";
input string ConnectionToken = "";
input string Environment = "demo";
input bool EnableDebugLogs = true;
input int RequestTimeoutMs = 5000;
input bool EnableHandshakeOnInit = true;
input bool EnableEventSending = true;
input bool EnableChartStatus = true;

string TRAxisEaName = "Traxis MT5 Bridge";
string TRAxisEaVersion = "0.1.0";

bool g_handshake_attempted = false;
bool g_handshake_ok = false;
string g_handshake_status = "idle";
string g_last_send_status = "idle";
string g_last_send_at = "";
string g_last_error = "";
int g_last_http_status = 0;
string g_last_http_body = "";
string g_events_url = "";
string g_handshake_url = "";
ulong g_capture_sequence = 0;
string g_pending_payloads[];
string g_pending_summaries[];

int TRAxisQueueLimit = 256;
int TRAxisFlushBatchSize = 8;

struct TraxisHttpResponse
  {
   bool              ok;
   int               status_code;
   string            body;
   string            response_headers;
   int               error_code;
   string            error_message;
  };

string TrimString(const string value)
  {
   string result=value;
   StringTrimLeft(result);
   StringTrimRight(result);
   return result;
  }

string NormalizeBaseUrl(const string value)
  {
   string url=TrimString(value);
   while(StringLen(url)>0 && StringSubstr(url,StringLen(url)-1,1)=="/")
     {
      url=StringSubstr(url,0,StringLen(url)-1);
     }
   return url;
  }

string TruncateForLog(const string value,const int max_length=400)
  {
   if(StringLen(value)<=max_length)
      return value;

   return StringSubstr(value,0,max_length)+"...";
  }

void LogLine(const string level,const string message)
  {
   PrintFormat("[TraxisMT5] [%s] %s",level,message);
  }

void LogInfo(const string message)
  {
   LogLine("INFO",message);
  }

void LogWarn(const string message)
  {
   LogLine("WARN",message);
  }

void LogError(const string message)
  {
   LogLine("ERROR",message);
  }

void LogDebug(const string message)
  {
   if(!EnableDebugLogs)
      return;

   LogLine("DEBUG",message);
  }

string JsonEscape(const string value)
  {
   string escaped=value;
   StringReplace(escaped,"\\","\\\\");
   StringReplace(escaped,"\"","\\\"");
   StringReplace(escaped,"\r","\\r");
   StringReplace(escaped,"\n","\\n");
   StringReplace(escaped,"\t","\\t");
   return escaped;
  }

string JsonStringValue(const string value)
  {
   return "\""+JsonEscape(value)+"\"";
  }

string JsonNullableString(const string value)
  {
   string trimmed=TrimString(value);
   if(trimmed=="")
      return "null";

   return JsonStringValue(trimmed);
  }

string JsonBoolValue(const bool value)
  {
   if(value)
      return "true";

   return "false";
  }

string JsonLongValue(const long value)
  {
   return StringFormat("%I64d",value);
  }

string JsonULongValue(const ulong value)
  {
   return StringFormat("%I64u",value);
  }

string JsonDoubleValue(const double value,const int digits=8)
  {
   return DoubleToString(value,digits);
  }

string JsonKnownDouble(const bool is_known,const double value,const int digits=8)
  {
   if(!is_known)
      return "null";

   return JsonDoubleValue(value,digits);
  }

string JsonTicketValue(const ulong ticket)
  {
   if(ticket==0)
      return "null";

   return JsonStringValue(JsonULongValue(ticket));
  }

string JsonIdentifierValue(const long identifier)
  {
   if(identifier<=0)
      return "null";

   return JsonStringValue(JsonLongValue(identifier));
  }

void JsonAddField(string &json,bool &is_first,const string key,const string raw_value)
  {
   if(!is_first)
      json+=",";

   json+=JsonStringValue(key)+":"+raw_value;
   is_first=false;
  }

string FormatDateTimeIso(const datetime timestamp)
  {
   if(timestamp<=0)
      return "";

   MqlDateTime parts;
   TimeToStruct(timestamp,parts);

   return StringFormat("%04d-%02d-%02dT%02d:%02d:%02dZ",
                       parts.year,
                       parts.mon,
                       parts.day,
                       parts.hour,
                       parts.min,
                       parts.sec);
  }

string FormatMillisecondsIso(const long timestamp_msc)
  {
   if(timestamp_msc<=0)
      return "";

   datetime timestamp=(datetime)(timestamp_msc/1000);
   return FormatDateTimeIso(timestamp);
  }

string CurrentIsoTimestamp()
  {
   datetime timestamp=TimeGMT();
   if(timestamp<=0)
      timestamp=TimeCurrent();
   if(timestamp<=0)
      timestamp=TimeLocal();

   return FormatDateTimeIso(timestamp);
  }

string BuildTimezoneLabel()
  {
   int diff_minutes=(int)((TimeLocal()-TimeGMT())/60);
   int abs_minutes=diff_minutes;
   if(abs_minutes<0)
      abs_minutes=-abs_minutes;

   string sign="+";
   if(diff_minutes<0)
      sign="-";

   return StringFormat("UTC%s%02d:%02d",sign,abs_minutes/60,abs_minutes%60);
  }

string NormalizeEnvironmentInput()
  {
   string value=TrimString(Environment);
   StringToLower(value);

   if(value=="live" || value=="real")
      return "live";
   if(value=="demo")
      return "demo";

   return "unknown";
  }

string ResolveTradeModeLabel()
  {
   ENUM_ACCOUNT_TRADE_MODE trade_mode=(ENUM_ACCOUNT_TRADE_MODE)AccountInfoInteger(ACCOUNT_TRADE_MODE);

   switch(trade_mode)
     {
      case ACCOUNT_TRADE_MODE_DEMO:
         return "demo";
      case ACCOUNT_TRADE_MODE_REAL:
         return "live";
      case ACCOUNT_TRADE_MODE_CONTEST:
         return "demo";
      default:
         return NormalizeEnvironmentInput();
     }
  }

string ResolveDirectionLabel(const string enum_name)
  {
   string normalized=enum_name;
   StringToUpper(normalized);

   if(StringFind(normalized,"BUY")>=0)
      return "BUY";
   if(StringFind(normalized,"SELL")>=0)
      return "SELL";

   return "";
  }

string ResolveDirection(const MqlTradeTransaction &trans,const string deal_type_name)
  {
   string direction=ResolveDirectionLabel(deal_type_name);
   if(direction!="")
      return direction;

   direction=ResolveDirectionLabel(EnumToString(trans.order_type));
   if(direction!="")
      return direction;

   direction=ResolveDirectionLabel(EnumToString(trans.deal_type));
   return direction;
  }

bool ValidateInputs(string &error_message)
  {
   string base_url=NormalizeBaseUrl(ApiBaseUrl);
   string token=TrimString(ConnectionToken);

   if(base_url=="")
     {
      error_message="ApiBaseUrl is required.";
      return false;
     }

   if(StringFind(base_url,"http://")!=0 && StringFind(base_url,"https://")!=0)
     {
      error_message="ApiBaseUrl must start with http:// or https://.";
      return false;
     }

   if(token=="")
     {
      error_message="ConnectionToken is required.";
      return false;
     }

   if(RequestTimeoutMs<1000)
     {
      error_message="RequestTimeoutMs must be at least 1000.";
      return false;
     }

   return true;
  }

void UpdateChartStatus()
  {
   if(!EnableChartStatus)
      return;

   string status=TRAxisEaName+" v"+TRAxisEaVersion;
   status+="\nHandshake: "+g_handshake_status;
   status+="\nEvents: "+g_last_send_status;
   status+="\nLast HTTP: ";
   if(g_last_http_status==0)
      status+="-";
   else
      status+=IntegerToString(g_last_http_status);

   status+="\nLast activity: ";
   if(g_last_send_at=="")
      status+="-";
   else
      status+=g_last_send_at;

   if(g_last_error!="")
      status+="\nLast error: "+g_last_error;

   Comment(status);
  }

bool StringToUtf8Bytes(const string value,char &buffer[])
  {
   ArrayResize(buffer,0);

   int written=StringToCharArray(value,buffer,0,WHOLE_ARRAY,CP_UTF8);
   if(written<=0)
      return false;

   if(ArraySize(buffer)>0 && buffer[ArraySize(buffer)-1]==0)
      ArrayResize(buffer,ArraySize(buffer)-1);

   return true;
  }

string Utf8BytesToString(const char &buffer[])
  {
   if(ArraySize(buffer)<=0)
      return "";

   return CharArrayToString(buffer,0,ArraySize(buffer),CP_UTF8);
  }

string BuildCapabilitiesJson()
  {
   string json="[";
   json+=JsonStringValue("OnTradeTransaction");
   json+=","+JsonStringValue("single_event_post");
   json+=","+JsonStringValue("http_webrequest");
   json+=","+JsonStringValue("chart_status");
   json+="]";
   return json;
  }

string BuildAccountJson()
  {
   string json="{";
   bool first=true;

   JsonAddField(json,first,"login",JsonStringValue(JsonLongValue(AccountInfoInteger(ACCOUNT_LOGIN))));
   JsonAddField(json,first,"server",JsonNullableString(AccountInfoString(ACCOUNT_SERVER)));
   JsonAddField(json,first,"company",JsonNullableString(AccountInfoString(ACCOUNT_COMPANY)));
   JsonAddField(json,first,"name",JsonNullableString(AccountInfoString(ACCOUNT_NAME)));
   JsonAddField(json,first,"currency",JsonNullableString(AccountInfoString(ACCOUNT_CURRENCY)));
   JsonAddField(json,first,"leverage",JsonLongValue(AccountInfoInteger(ACCOUNT_LEVERAGE)));
   JsonAddField(json,first,"trade_mode",JsonNullableString(ResolveTradeModeLabel()));
   json+="}";

   return json;
  }

string BuildTerminalJson()
  {
   string json="{";
   bool first=true;

   JsonAddField(json,first,"name",JsonNullableString(TerminalInfoString(TERMINAL_NAME)));
   JsonAddField(json,first,"build",JsonLongValue(TerminalInfoInteger(TERMINAL_BUILD)));
   JsonAddField(json,first,"language",JsonNullableString(TerminalInfoString(TERMINAL_LANGUAGE)));
   JsonAddField(json,first,"timezone",JsonNullableString(BuildTimezoneLabel()));
   json+="}";

   return json;
  }

string BuildEaJson()
  {
   string json="{";
   bool first=true;

   JsonAddField(json,first,"name",JsonStringValue(TRAxisEaName));
   JsonAddField(json,first,"version",JsonStringValue(TRAxisEaVersion));
   JsonAddField(json,first,"capabilities",BuildCapabilitiesJson());
   json+="}";

   return json;
  }

string BuildHandshakePayload()
  {
   string json="{";
   bool first=true;

   JsonAddField(json,first,"sent_at",JsonStringValue(CurrentIsoTimestamp()));
   JsonAddField(json,first,"account",BuildAccountJson());
   JsonAddField(json,first,"terminal",BuildTerminalJson());
   JsonAddField(json,first,"ea",BuildEaJson());
   json+="}";

   return json;
  }

TraxisHttpResponse SendJsonPost(const string url,const string json_payload)
  {
   TraxisHttpResponse response;
   response.ok=false;
   response.status_code=-1;
   response.body="";
   response.response_headers="";
   response.error_code=0;
   response.error_message="";

   char request_body[];
   char response_body[];
   if(!StringToUtf8Bytes(json_payload,request_body))
     {
      response.error_code=-1;
      response.error_message="Failed to encode JSON payload.";
      return response;
     }

   string headers="";
   headers+="Content-Type: application/json\r\n";
   headers+="Accept: application/json\r\n";
   headers+="Authorization: Bearer "+TrimString(ConnectionToken)+"\r\n";
   headers+="User-Agent: TraxisMT5Bridge/"+TRAxisEaVersion+"\r\n";

   ResetLastError();
   string response_headers="";
   int status_code=WebRequest("POST",url,headers,RequestTimeoutMs,request_body,response_body,response_headers);
   int last_error=GetLastError();

   response.status_code=status_code;
   response.body=Utf8BytesToString(response_body);
   response.response_headers=response_headers;
   response.error_code=last_error;
   response.ok=(status_code>=200 && status_code<300);

   if(status_code==-1)
      response.error_message=StringFormat("WebRequest failed. error=%d",last_error);
   else
     {
      if(!response.ok)
         response.error_message=StringFormat("HTTP %d",status_code);
     }

   return response;
  }

string ExtractJsonStringField(const string json,const string field_name)
  {
   string key="\""+field_name+"\"";
   int key_pos=StringFind(json,key);
   if(key_pos<0)
      return "";

   int colon_pos=StringFind(json,":",key_pos+StringLen(key));
   if(colon_pos<0)
      return "";

   int start=colon_pos+1;
   int length=StringLen(json);
   while(start<length)
     {
      string current=StringSubstr(json,start,1);
      if(current==" " || current=="\r" || current=="\n" || current=="\t")
         start++;
      else
         break;
     }

   if(start>=length || StringSubstr(json,start,1)!="\"")
      return "";

   start++;
   string value="";
   bool escape_next=false;

   for(int index=start; index<length; index++)
     {
      string current=StringSubstr(json,index,1);

      if(escape_next)
        {
         if(current=="n")
            value+="\n";
         else
           if(current=="r")
              value+="\r";
           else
             if(current=="t")
                value+="\t";
             else
                value+=current;

         escape_next=false;
         continue;
        }

      if(current=="\\")
        {
         escape_next=true;
         continue;
        }

      if(current=="\"")
         return value;

      value+=current;
     }

   return "";
  }

bool TryLoadDealContext(const ulong deal_ticket,
                        long &deal_time_msc,
                        double &deal_profit,
                        double &deal_commission,
                        double &deal_swap,
                        long &position_identifier,
                        string &deal_type_name,
                        string &deal_entry_name,
                        string &deal_comment,
                        string &deal_reason_name,
                        double &deal_price,
                        double &deal_volume,
                        string &deal_symbol)
  {
   deal_time_msc=0;
   deal_profit=0.0;
   deal_commission=0.0;
   deal_swap=0.0;
   position_identifier=0;
   deal_type_name="";
   deal_entry_name="";
   deal_comment="";
   deal_reason_name="";
   deal_price=0.0;
   deal_volume=0.0;
   deal_symbol="";

   if(deal_ticket==0)
      return false;

   ResetLastError();
   if(!HistoryDealSelect(deal_ticket))
     {
      LogDebug(StringFormat("HistoryDealSelect failed for deal=%I64u error=%d",deal_ticket,GetLastError()));
      return false;
     }

   deal_time_msc=(long)HistoryDealGetInteger(deal_ticket,DEAL_TIME_MSC);
   deal_profit=HistoryDealGetDouble(deal_ticket,DEAL_PROFIT);
   deal_commission=HistoryDealGetDouble(deal_ticket,DEAL_COMMISSION);
   deal_swap=HistoryDealGetDouble(deal_ticket,DEAL_SWAP);
   position_identifier=(long)HistoryDealGetInteger(deal_ticket,DEAL_POSITION_ID);
   deal_type_name=EnumToString((ENUM_DEAL_TYPE)HistoryDealGetInteger(deal_ticket,DEAL_TYPE));
   deal_entry_name=EnumToString((ENUM_DEAL_ENTRY)HistoryDealGetInteger(deal_ticket,DEAL_ENTRY));
   deal_comment=HistoryDealGetString(deal_ticket,DEAL_COMMENT);
   deal_reason_name=EnumToString((ENUM_DEAL_REASON)HistoryDealGetInteger(deal_ticket,DEAL_REASON));
   deal_price=HistoryDealGetDouble(deal_ticket,DEAL_PRICE);
   deal_volume=HistoryDealGetDouble(deal_ticket,DEAL_VOLUME);
   deal_symbol=HistoryDealGetString(deal_ticket,DEAL_SYMBOL);

   return true;
  }

long ResolvePositionIdentifier(const MqlTradeTransaction &trans,const long deal_position_identifier)
  {
   if(deal_position_identifier>0)
      return deal_position_identifier;

   if(trans.position>0)
     {
      ResetLastError();
      if(PositionSelectByTicket(trans.position))
        {
         long current_identifier=PositionGetInteger(POSITION_IDENTIFIER);
         if(current_identifier>0)
            return current_identifier;
        }
      else
        {
         LogDebug(StringFormat("PositionSelectByTicket failed for ticket=%I64u error=%d",trans.position,GetLastError()));
        }
     }

   if(trans.symbol!="" && AccountInfoInteger(ACCOUNT_MARGIN_MODE)!=ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
     {
      ResetLastError();
      if(PositionSelect(trans.symbol))
        {
         long symbol_identifier=PositionGetInteger(POSITION_IDENTIFIER);
         if(symbol_identifier>0)
            return symbol_identifier;
        }
     }

   return 0;
  }

string BuildTransactionJson(const MqlTradeTransaction &trans,const long position_identifier)
  {
   string json="{";
   bool first=true;

   JsonAddField(json,first,"type",JsonNullableString(EnumToString(trans.type)));
   JsonAddField(json,first,"order",JsonTicketValue(trans.order));
   JsonAddField(json,first,"deal",JsonTicketValue(trans.deal));
   JsonAddField(json,first,"symbol",JsonNullableString(trans.symbol));
   JsonAddField(json,first,"order_type",JsonNullableString(EnumToString(trans.order_type)));
   JsonAddField(json,first,"order_state",JsonNullableString(EnumToString(trans.order_state)));
   JsonAddField(json,first,"deal_type",JsonNullableString(EnumToString(trans.deal_type)));
   JsonAddField(json,first,"time_type",JsonNullableString(EnumToString(trans.time_type)));
   JsonAddField(json,first,"time_expiration",JsonNullableString(FormatDateTimeIso(trans.time_expiration)));
   JsonAddField(json,first,"price",JsonKnownDouble(MathAbs(trans.price)>0.0,trans.price));
   JsonAddField(json,first,"price_trigger",JsonKnownDouble(MathAbs(trans.price_trigger)>0.0,trans.price_trigger));
   JsonAddField(json,first,"price_sl",JsonKnownDouble(MathAbs(trans.price_sl)>0.0,trans.price_sl));
   JsonAddField(json,first,"price_tp",JsonKnownDouble(MathAbs(trans.price_tp)>0.0,trans.price_tp));
   JsonAddField(json,first,"volume",JsonKnownDouble(MathAbs(trans.volume)>0.0,trans.volume));
   JsonAddField(json,first,"position",JsonTicketValue(trans.position));
   JsonAddField(json,first,"position_by",JsonTicketValue(trans.position_by));
   JsonAddField(json,first,"position_identifier",JsonIdentifierValue(position_identifier));
   json+="}";

   return json;
  }

string BuildRequestJson(const MqlTradeRequest &request)
  {
   string json="{";
   bool first=true;

   JsonAddField(json,first,"action",JsonNullableString(EnumToString(request.action)));
   JsonAddField(json,first,"magic",JsonLongValue((long)request.magic));
   JsonAddField(json,first,"order",JsonTicketValue(request.order));
   JsonAddField(json,first,"symbol",JsonNullableString(request.symbol));
   JsonAddField(json,first,"volume",JsonKnownDouble(MathAbs(request.volume)>0.0,request.volume));
   JsonAddField(json,first,"price",JsonKnownDouble(MathAbs(request.price)>0.0,request.price));
   JsonAddField(json,first,"stoplimit",JsonKnownDouble(MathAbs(request.stoplimit)>0.0,request.stoplimit));
   JsonAddField(json,first,"sl",JsonKnownDouble(MathAbs(request.sl)>0.0,request.sl));
   JsonAddField(json,first,"tp",JsonKnownDouble(MathAbs(request.tp)>0.0,request.tp));
   JsonAddField(json,first,"deviation",JsonLongValue(request.deviation));
   JsonAddField(json,first,"type",JsonNullableString(EnumToString(request.type)));
   JsonAddField(json,first,"type_filling",JsonNullableString(EnumToString(request.type_filling)));
   JsonAddField(json,first,"type_time",JsonNullableString(EnumToString(request.type_time)));
   JsonAddField(json,first,"expiration",JsonNullableString(FormatDateTimeIso(request.expiration)));
   JsonAddField(json,first,"comment",JsonNullableString(request.comment));
   JsonAddField(json,first,"position",JsonTicketValue(request.position));
   JsonAddField(json,first,"position_by",JsonTicketValue(request.position_by));
   json+="}";

   return json;
  }

string BuildResultJson(const MqlTradeResult &result)
  {
   string json="{";
   bool first=true;

   JsonAddField(json,first,"retcode",JsonLongValue((long)result.retcode));
   JsonAddField(json,first,"deal",JsonTicketValue(result.deal));
   JsonAddField(json,first,"order",JsonTicketValue(result.order));
   JsonAddField(json,first,"volume",JsonKnownDouble(MathAbs(result.volume)>0.0,result.volume));
   JsonAddField(json,first,"price",JsonKnownDouble(MathAbs(result.price)>0.0,result.price));
   JsonAddField(json,first,"bid",JsonKnownDouble(MathAbs(result.bid)>0.0,result.bid));
   JsonAddField(json,first,"ask",JsonKnownDouble(MathAbs(result.ask)>0.0,result.ask));
   JsonAddField(json,first,"comment",JsonNullableString(result.comment));
   JsonAddField(json,first,"request_id",JsonLongValue((long)result.request_id));
   JsonAddField(json,first,"retcode_external",JsonLongValue((long)result.retcode_external));
   json+="}";

   return json;
  }

string ResolveTransactionTimestamp(const long deal_time_msc)
  {
   if(deal_time_msc>0)
      return FormatMillisecondsIso(deal_time_msc);

   datetime fallback=TimeTradeServer();
   if(fallback<=0)
      fallback=TimeCurrent();
   if(fallback<=0)
      fallback=TimeLocal();

   return FormatDateTimeIso(fallback);
  }

string BuildClientEventId(const MqlTradeTransaction &trans,const ulong capture_sequence)
  {
   return StringFormat("login:%I64d|seq:%I64u|type:%s|order:%I64u|deal:%I64u|position:%I64u",
                       AccountInfoInteger(ACCOUNT_LOGIN),
                       capture_sequence,
                       EnumToString(trans.type),
                       trans.order,
                       trans.deal,
                       trans.position);
  }

string BuildEventJson(const MqlTradeTransaction &trans,const MqlTradeRequest &request,const MqlTradeResult &result,const ulong capture_sequence)
  {
   long deal_time_msc=0;
   double deal_profit=0.0;
   double deal_commission=0.0;
   double deal_swap=0.0;
   long deal_position_identifier=0;
   string deal_type_name="";
   string deal_entry_name="";
   string deal_comment="";
   string deal_reason_name="";
   double deal_price=0.0;
   double deal_volume=0.0;
   string deal_symbol="";
   bool has_deal_context=TryLoadDealContext(trans.deal,
                                            deal_time_msc,
                                            deal_profit,
                                            deal_commission,
                                            deal_swap,
                                            deal_position_identifier,
                                            deal_type_name,
                                            deal_entry_name,
                                            deal_comment,
                                            deal_reason_name,
                                            deal_price,
                                            deal_volume,
                                            deal_symbol);

   long position_identifier=ResolvePositionIdentifier(trans,deal_position_identifier);
   string direction=ResolveDirection(trans,deal_type_name);
   string symbol=trans.symbol;
   if(symbol=="" && deal_symbol!="")
      symbol=deal_symbol;

   double event_price=trans.price;
   bool event_price_known=(MathAbs(trans.price)>0.0);
   if(has_deal_context && MathAbs(deal_price)>0.0)
     {
      event_price=deal_price;
      event_price_known=true;
     }

   double event_volume=trans.volume;
   bool event_volume_known=(MathAbs(trans.volume)>0.0);
   if(has_deal_context && MathAbs(deal_volume)>0.0)
     {
      event_volume=deal_volume;
      event_volume_known=true;
     }

   string transaction_time=ResolveTransactionTimestamp(deal_time_msc);
   string client_event_id=BuildClientEventId(trans,capture_sequence);

   string json="{";
   bool first=true;

   JsonAddField(json,first,"event_type",JsonNullableString(EnumToString(trans.type)));
   JsonAddField(json,first,"transaction_time",JsonNullableString(transaction_time));
   JsonAddField(json,first,"transaction_time_msc",deal_time_msc>0 ? JsonLongValue(deal_time_msc) : "null");
   JsonAddField(json,first,"order_ticket",JsonTicketValue(trans.order));
   JsonAddField(json,first,"deal_ticket",JsonTicketValue(trans.deal));
   JsonAddField(json,first,"position_ticket",JsonTicketValue(trans.position));
   JsonAddField(json,first,"position_identifier",JsonIdentifierValue(position_identifier));
   JsonAddField(json,first,"symbol",JsonNullableString(symbol));
   JsonAddField(json,first,"direction",JsonNullableString(direction));
   JsonAddField(json,first,"volume",JsonKnownDouble(event_volume_known,event_volume));
   JsonAddField(json,first,"price",JsonKnownDouble(event_price_known,event_price));
   JsonAddField(json,first,"profit",JsonKnownDouble(has_deal_context,deal_profit));
   JsonAddField(json,first,"commission",JsonKnownDouble(has_deal_context,deal_commission));
   JsonAddField(json,first,"swap",JsonKnownDouble(has_deal_context,deal_swap));
   JsonAddField(json,first,"transaction",BuildTransactionJson(trans,position_identifier));
   JsonAddField(json,first,"request",BuildRequestJson(request));
   JsonAddField(json,first,"result",BuildResultJson(result));
   JsonAddField(json,first,"client_event_id",JsonStringValue(client_event_id));
   JsonAddField(json,first,"client_capture_sequence",JsonULongValue(capture_sequence));
   JsonAddField(json,first,"captured_at",JsonStringValue(CurrentIsoTimestamp()));
   JsonAddField(json,first,"deal_entry",JsonNullableString(deal_entry_name));
   JsonAddField(json,first,"deal_reason",JsonNullableString(deal_reason_name));
   JsonAddField(json,first,"deal_comment",JsonNullableString(deal_comment));
   JsonAddField(json,first,"terminal_connected",JsonBoolValue(TerminalInfoInteger(TERMINAL_CONNECTED)!=0));
   JsonAddField(json,first,"account_trade_allowed",JsonBoolValue(AccountInfoInteger(ACCOUNT_TRADE_ALLOWED)!=0));
   JsonAddField(json,first,"expert_trade_allowed",JsonBoolValue(AccountInfoInteger(ACCOUNT_TRADE_EXPERT)!=0));
   json+="}";

   return json;
  }

string BuildEventsPayload(const string event_json,const ulong capture_sequence)
  {
   string batch_id=StringFormat("mt5-%I64d-%I64u",AccountInfoInteger(ACCOUNT_LOGIN),capture_sequence);

   string json="{";
   bool first=true;

   JsonAddField(json,first,"batch_id",JsonStringValue(batch_id));
   JsonAddField(json,first,"sent_at",JsonStringValue(CurrentIsoTimestamp()));
   JsonAddField(json,first,"account",BuildAccountJson());
   JsonAddField(json,first,"terminal",BuildTerminalJson());
   JsonAddField(json,first,"ea",BuildEaJson());
   JsonAddField(json,first,"events","["+event_json+"]");
   json+="}";

   return json;
  }

int PendingEventCount()
  {
   return ArraySize(g_pending_payloads);
  }

bool QueueTradeEvent(const MqlTradeTransaction &trans,const MqlTradeRequest &request,const MqlTradeResult &result)
  {
   ulong capture_sequence=++g_capture_sequence;
   string event_json=BuildEventJson(trans,request,result,capture_sequence);
   string payload=BuildEventsPayload(event_json,capture_sequence);
   string summary=StringFormat("type=%s order=%I64u deal=%I64u position=%I64u symbol=%s",
                               EnumToString(trans.type),
                               trans.order,
                               trans.deal,
                               trans.position,
                               trans.symbol);

   int pending=PendingEventCount();
   if(pending>=TRAxisQueueLimit)
     {
      g_last_send_status="queue_full";
      g_last_send_at=CurrentIsoTimestamp();
      g_last_error=StringFormat("Local MT5 queue is full (%d pending).",pending);
      LogError("MT5 event dropped because the local queue is full.");
      UpdateChartStatus();
      return false;
     }

   ArrayResize(g_pending_payloads,pending+1);
   ArrayResize(g_pending_summaries,pending+1);
   g_pending_payloads[pending]=payload;
   g_pending_summaries[pending]=summary;

   g_last_send_status="queued";
   g_last_send_at=CurrentIsoTimestamp();
   g_last_error="";

   LogInfo(StringFormat("Queued MT5 event %s pending=%d",
                        summary,
                        PendingEventCount()));
   LogDebug("Queued events payload: "+TruncateForLog(payload,1200));
   UpdateChartStatus();
   return true;
  }

void RemoveFirstPendingEvent()
  {
   int pending=PendingEventCount();
   if(pending<=0)
      return;

   for(int index=1; index<pending; index++)
     {
      g_pending_payloads[index-1]=g_pending_payloads[index];
      g_pending_summaries[index-1]=g_pending_summaries[index];
     }

   ArrayResize(g_pending_payloads,pending-1);
   ArrayResize(g_pending_summaries,pending-1);
  }

bool FlushOnePendingEvent()
  {
   int pending=PendingEventCount();
   if(pending<=0)
      return false;

   string payload=g_pending_payloads[0];
   string summary=g_pending_summaries[0];

   LogInfo("Sending queued MT5 event "+summary);
   TraxisHttpResponse response=SendJsonPost(g_events_url,payload);

   g_last_http_status=response.status_code;
   g_last_http_body=response.body;
   g_last_send_at=CurrentIsoTimestamp();

   if(response.ok)
     {
      RemoveFirstPendingEvent();
      g_last_send_status="sent";
      g_last_error="";
      LogInfo(StringFormat("MT5 event accepted. http=%d pending=%d body=%s",
                           response.status_code,
                           PendingEventCount(),
                           TruncateForLog(response.body,500)));
      UpdateChartStatus();
      return true;
     }

   g_last_send_status="error";
   g_last_error=response.error_message;
   if(response.body!="")
      g_last_error=g_last_error+" body="+TruncateForLog(response.body,300);

   if(response.status_code==-1)
      LogError(StringFormat("MT5 queued event send failed. %s",g_last_error));
   else
      LogError(StringFormat("MT5 queued event rejected. http=%d body=%s",
                            response.status_code,
                            TruncateForLog(response.body,500)));

   UpdateChartStatus();
   return false;
  }

void FlushPendingEvents(const int max_events)
  {
   if(!EnableEventSending)
      return;

   int limit=max_events;
   if(limit<=0)
      limit=1;

   for(int index=0; index<limit; index++)
     {
      if(PendingEventCount()<=0)
         return;

      if(!FlushOnePendingEvent())
         return;
     }
  }

bool PerformHandshake()
  {
   g_handshake_attempted=true;
   g_handshake_status="sending";
   UpdateChartStatus();

   string payload=BuildHandshakePayload();
   LogInfo("Sending MT5 handshake to Traxis backend.");
   LogDebug("Handshake payload: "+TruncateForLog(payload,900));

   TraxisHttpResponse response=SendJsonPost(g_handshake_url,payload);
   g_last_http_status=response.status_code;
   g_last_http_body=response.body;
   g_last_send_at=CurrentIsoTimestamp();

   if(response.ok)
     {
      g_handshake_ok=true;
      g_handshake_status="ok";
      g_last_error="";

      string server_events_url=ExtractJsonStringField(response.body,"eventsUrl");
      if(server_events_url!="" && server_events_url!=g_events_url)
         LogWarn(StringFormat("Handshake returned eventsUrl=%s, but the EA will keep the configured events endpoint=%s to avoid WebRequest origin mismatches.",
                              server_events_url,
                              g_events_url));

      LogInfo(StringFormat("Handshake succeeded. http=%d eventsUrl=%s",
                           response.status_code,
                           g_events_url));
      LogDebug("Handshake response: "+TruncateForLog(response.body,900));
      UpdateChartStatus();
      return true;
     }

   g_handshake_ok=false;
   g_handshake_status="error";
   g_last_error=response.error_message;
   if(response.body!="")
      g_last_error=g_last_error+" body="+TruncateForLog(response.body,300);

   if(response.status_code==-1)
      LogError(StringFormat("Handshake failed. %s",g_last_error));
   else
      LogError(StringFormat("Handshake rejected. http=%d body=%s",
                            response.status_code,
                            TruncateForLog(response.body,500)));

   UpdateChartStatus();
   return false;
  }

bool SendTradeEvent(const MqlTradeTransaction &trans,const MqlTradeRequest &request,const MqlTradeResult &result)
  {
   ulong capture_sequence=++g_capture_sequence;
   string event_json=BuildEventJson(trans,request,result,capture_sequence);
   string payload=BuildEventsPayload(event_json,capture_sequence);

   LogInfo(StringFormat("Sending MT5 event type=%s order=%I64u deal=%I64u position=%I64u symbol=%s",
                        EnumToString(trans.type),
                        trans.order,
                        trans.deal,
                        trans.position,
                        trans.symbol));
   LogDebug("Events payload: "+TruncateForLog(payload,1200));

   TraxisHttpResponse response=SendJsonPost(g_events_url,payload);

   g_last_http_status=response.status_code;
   g_last_http_body=response.body;
   g_last_send_at=CurrentIsoTimestamp();

   if(response.ok)
     {
      g_last_send_status="sent";
      g_last_error="";
      LogInfo(StringFormat("MT5 event accepted. http=%d body=%s",
                           response.status_code,
                           TruncateForLog(response.body,500)));
      UpdateChartStatus();
      return true;
     }

   g_last_send_status="error";
   g_last_error=response.error_message;
   if(response.body!="")
      g_last_error=g_last_error+" body="+TruncateForLog(response.body,300);

   if(response.status_code==-1)
      LogError(StringFormat("MT5 event send failed. %s",g_last_error));
   else
      LogError(StringFormat("MT5 event rejected. http=%d body=%s",
                            response.status_code,
                            TruncateForLog(response.body,500)));

   UpdateChartStatus();
   return false;
  }

int OnInit()
  {
   string error_message="";
   if(!ValidateInputs(error_message))
     {
      g_handshake_status="config_error";
      g_last_send_status="blocked";
      g_last_error=error_message;
      LogWarn("EA initialized with pending configuration. "+error_message);
      UpdateChartStatus();
      return INIT_SUCCEEDED;
     }

   string normalized_base_url=NormalizeBaseUrl(ApiBaseUrl);
   g_handshake_url=normalized_base_url+"/api/mt5/handshake";
   g_events_url=normalized_base_url+"/api/mt5/events";
   g_last_send_status="idle";
   g_last_error="";
   g_last_http_status=0;
   ArrayResize(g_pending_payloads,0);
   ArrayResize(g_pending_summaries,0);

   LogInfo(StringFormat("Initializing %s v%s",TRAxisEaName,TRAxisEaVersion));
   LogInfo(StringFormat("Configured backend=%s environment=%s handshake=%s events=%s debug=%s timeout=%dms",
                        normalized_base_url,
                        NormalizeEnvironmentInput(),
                        EnableHandshakeOnInit ? "on" : "off",
                        EnableEventSending ? "on" : "off",
                        EnableDebugLogs ? "on" : "off",
                        RequestTimeoutMs));

   g_handshake_status="ready";
   UpdateChartStatus();

   if(EnableHandshakeOnInit)
      PerformHandshake();
   else
      LogWarn("Handshake on init is disabled. The EA will still try to send events if they occur.");

   EventSetTimer(1);
   UpdateChartStatus();
   return INIT_SUCCEEDED;
  }

void OnTradeTransaction(const MqlTradeTransaction &trans,const MqlTradeRequest &request,const MqlTradeResult &result)
  {
   LogInfo(StringFormat("OnTradeTransaction received type=%s order=%I64u deal=%I64u position=%I64u symbol=%s volume=%s",
                        EnumToString(trans.type),
                        trans.order,
                        trans.deal,
                        trans.position,
                        trans.symbol,
                        DoubleToString(trans.volume,8)));

   if(!EnableEventSending)
     {
      g_last_send_status="disabled";
      g_last_send_at=CurrentIsoTimestamp();
      LogWarn("Event sending is disabled. Event observed locally only.");
      UpdateChartStatus();
      return;
     }

   QueueTradeEvent(trans,request,result);
  }

void OnTimer()
  {
   FlushPendingEvents(TRAxisFlushBatchSize);
  }

void OnDeinit(const int reason)
  {
   LogInfo(StringFormat("Deinitializing %s. reason=%d",TRAxisEaName,reason));
   EventKillTimer();

   if(EnableChartStatus)
      Comment("");
  }
