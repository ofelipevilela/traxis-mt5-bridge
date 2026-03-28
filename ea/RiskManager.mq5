//+------------------------------------------------------------------+
//|                                              RiskManager.mq5     |
//+------------------------------------------------------------------+
#property copyright "Risk Manager"
#property version   "7.22"
#property strict

#include <Trade\Trade.mqh>

input group "=== RISCO ==="
input double InpRiskUSD         = 25.0;
input int    InpMaxTradesDay    = 3;
input ulong  InpMagicNumber     = 123456;

input group "=== PROTEÇÃO ==="
input bool   InpBlockManual     = true;
input double InpMaxDailyLossUSD = 0.0;

input group "=== PAINEL ==="
input int    InpMarginRight     = 20;
input int    InpMarginTop       = 50;

#define LINE_ENTRY "RMLN_ENTRY"
#define LINE_SL    "RMLN_SL"
#define LINE_TP    "RMLN_TP"
#define PRE        "RM_"

#define GV_PANEL_X  "RM_PanelX"
#define GV_PANEL_Y  "RM_PanelY"

CTrade   Trade;

// Painel
int      PanelW         = 260;
int      PanelX         = 0;
int      PanelY         = 50;
bool     Minimized      = false;
int      TitleH         = 28;
int      BtnH           = 32;
int      BtnW           = 74;
int      BtnGap         = 7;

// Drag do painel
bool     Dragging       = false;
int      DragOffX       = 0;
int      DragOffY       = 0;

// Risco editável
double   RiskUSD        = 25.0;
int      MaxTrades      = 3;

// Modo de entrada
bool     PendingMode    = false;

// Diário
int      DailyTrades    = 0;
double   DailyStartBal  = 0;
datetime DailyReset     = 0;

// Histórico global
int      TotalWins      = 0;
int      TotalLosses    = 0;

// Calculados
double   CalcLot        = 0;
double   CalcSLpts      = 0;
double   CalcTPpts      = 0;
double   CalcRiskReal   = 0;
double   CalcReward     = 0;
double   CalcRR         = 0;
string   StatusMsg      = "Arraste SL e TP";
bool     Blocked        = false;

// Preços salvos (apenas para persistência entre timeframes)
double   SavedEntry     = 0;
double   SavedSL        = 0;
double   SavedTP        = 0;

int FullPanelH = 0;
int FullBtnY   = 0;

//+------------------------------------------------------------------+
void SavePanelPos()
{
    GlobalVariableSet(GV_PANEL_X, PanelX);
    GlobalVariableSet(GV_PANEL_Y, PanelY);
}

bool LoadPanelPos()
{
    if (!GlobalVariableCheck(GV_PANEL_X) || !GlobalVariableCheck(GV_PANEL_Y))
        return false;
    PanelX = (int)GlobalVariableGet(GV_PANEL_X);
    PanelY = (int)GlobalVariableGet(GV_PANEL_Y);
    return true;
}

void InitPanelPos()
{
    int cw = (int)ChartGetInteger(0, CHART_WIDTH_IN_PIXELS);
    PanelX = (cw > PanelW + InpMarginRight) ? cw - PanelW - InpMarginRight : 0;
    PanelY = InpMarginTop;
}

void ClampPanel()
{
    int cw = (int)ChartGetInteger(0, CHART_WIDTH_IN_PIXELS);
    int ch = (int)ChartGetInteger(0, CHART_HEIGHT_IN_PIXELS);
    PanelX = MathMax(0, MathMin(cw - PanelW,   PanelX));
    PanelY = MathMax(0, MathMin(ch - TitleH*2, PanelY));
}

void SaveLinePrices()
{
    if (PendingMode && ObjectFind(0, LINE_ENTRY) >= 0)
        SavedEntry = ObjectGetDouble(0, LINE_ENTRY, OBJPROP_PRICE);
    if (ObjectFind(0, LINE_SL) >= 0) SavedSL = ObjectGetDouble(0, LINE_SL, OBJPROP_PRICE);
    if (ObjectFind(0, LINE_TP) >= 0) SavedTP = ObjectGetDouble(0, LINE_TP, OBJPROP_PRICE);
}

void ReadEditFields()
{
    double v1 = StringToDouble(ObjectGetString(0, PRE+"EDIT_RISK",  OBJPROP_TEXT));
    int    v2 = (int)StringToInteger(ObjectGetString(0, PRE+"EDIT_MAXTR", OBJPROP_TEXT));
    if (v1 > 0) RiskUSD   = v1;
    if (v2 > 0) MaxTrades = v2;
}

datetime GetTodayMidnight()
{
    MqlDateTime dt; TimeToStruct(TimeCurrent(), dt);
    dt.hour=0; dt.min=0; dt.sec=0;
    return StructToTime(dt);
}

void RebuildPanel()
{
    ObjectsDeleteAll(0, PRE);
    CreatePanel();
    if (Minimized) ApplyMinimize();
    UpdateModeButton();
    Recalculate();
    UpdatePanel();
}

//+------------------------------------------------------------------+
int OnInit()
{
    RiskUSD   = InpRiskUSD;
    MaxTrades = InpMaxTradesDay;

    Trade.SetExpertMagicNumber(InpMagicNumber);
    Trade.SetDeviationInPoints(10);
    ChartSetInteger(0, CHART_DRAG_TRADE_LEVELS, false);
    ChartSetInteger(0, CHART_EVENT_MOUSE_MOVE,  true);
    ChartSetInteger(0, CHART_MOUSE_SCROLL,      true);

    DailyStartBal = AccountInfoDouble(ACCOUNT_BALANCE);
    DailyReset    = GetTodayMidnight();
    CountTodayTrades();
    LoadHistory();

    if (!LoadPanelPos())
        InitPanelPos();
    else
        ClampPanel();

    CreateLines();
    CreatePanel();

    Recalculate();
    UpdatePanel();
    ChartRedraw();
    return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
    SaveLinePrices();
    SavePanelPos();
    ChartSetInteger(0, CHART_MOUSE_SCROLL, true);
    ChartSetInteger(0, CHART_EVENT_MOUSE_MOVE, false);
    ObjectsDeleteAll(0, PRE);
    ObjectDelete(0, LINE_ENTRY);
    ObjectDelete(0, LINE_SL);
    ObjectDelete(0, LINE_TP);
    ChartRedraw();
}

void OnTick()
{
    CheckDailyReset();
    CheckDailyLoss();
    BlockManualTrades();

    // Sincroniza contador com histórico real a cada tick:
    // ordens pendentes canceladas nunca entram no histórico → nunca contadas.
    CountTodayTrades();

    Recalculate();
    UpdatePanel();
}

//+------------------------------------------------------------------+
void OnChartEvent(const int id, const long &lp, const double &dp, const string &sp)
{
    if (id == CHARTEVENT_MOUSE_MOVE)
    {
        int  mx   = (int)lp;
        int  my   = (int)dp;
        bool lBtn = ((int)StringToInteger(sp) & 1) != 0;

        if (!lBtn)
        {
            if (Dragging)
            {
                ChartSetInteger(0, CHART_MOUSE_SCROLL, true);
                SavePanelPos();
            }
            Dragging = false;
            return;
        }

        if (!Dragging)
        {
            bool overTitle  = (mx >= PanelX && mx <= PanelX + PanelW &&
                               my >= PanelY && my <= PanelY + TitleH);
            bool overMinBtn = (mx >= PanelX + PanelW - 88 && mx <= PanelX + PanelW - 4 &&
                               my >= PanelY + 4            && my <= PanelY + 24);
            if (overTitle && !overMinBtn)
            {
                Dragging = true;
                DragOffX = mx - PanelX;
                DragOffY = my - PanelY;
                ChartSetInteger(0, CHART_MOUSE_SCROLL, false);
            }
            return;
        }

        int cw = (int)ChartGetInteger(0, CHART_WIDTH_IN_PIXELS);
        int ch = (int)ChartGetInteger(0, CHART_HEIGHT_IN_PIXELS);
        PanelX = MathMax(0, MathMin(cw - PanelW,   mx - DragOffX));
        PanelY = MathMax(0, MathMin(ch - TitleH*2, my - DragOffY));

        RebuildPanel();
        ChartRedraw();
        return;
    }

    if (id == CHARTEVENT_CHART_CHANGE)
    {
        SaveLinePrices();
        ClampPanel();
        RebuildPanel();
        ChartRedraw();
        return;
    }

    if (id == CHARTEVENT_OBJECT_DRAG)
    {
        if (sp == LINE_ENTRY || sp == LINE_SL || sp == LINE_TP)
        {
            SaveLinePrices();
            Recalculate();
            UpdatePanel();
            ChartRedraw();
        }
        return;
    }

    if (id == CHARTEVENT_KEYDOWN && lp == 13)
    {
        ReadEditFields();
        Recalculate();
        UpdatePanel();
        ChartRedraw();
        return;
    }

    if (id == CHARTEVENT_OBJECT_CLICK)
    {
        if (sp == PRE+"BTN_MODE")
        {
            ObjectSetInteger(0, sp, OBJPROP_STATE, false);
            TogglePendingMode();
            ChartRedraw();
            return;
        }
        if (sp == PRE+"BTN_MINIMIZE")
        {
            ObjectSetInteger(0, sp, OBJPROP_STATE, false);
            Minimized = !Minimized;
            if (Minimized) ApplyMinimize(); else ApplyExpand();
            ChartRedraw();
            return;
        }
        if (sp == PRE+"BTN_UPDATE")
        {
            ObjectSetInteger(0, sp, OBJPROP_STATE, false);
            ReadEditFields();
            Recalculate();
            UpdatePanel();
            ChartRedraw();
            return;
        }
        if (sp == PRE+"BUY_BTN")   { ObjectSetInteger(0,sp,OBJPROP_STATE,false); ExecuteTrade(ORDER_TYPE_BUY);  ChartRedraw(); return; }
        if (sp == PRE+"SELL_BTN")  { ObjectSetInteger(0,sp,OBJPROP_STATE,false); ExecuteTrade(ORDER_TYPE_SELL); ChartRedraw(); return; }
        if (sp == PRE+"CLOSE_BTN") { ObjectSetInteger(0,sp,OBJPROP_STATE,false); CloseAll();                    ChartRedraw(); return; }

        ReadEditFields();
        Recalculate();
        UpdatePanel();
    }
}

//+------------------------------------------------------------------+
void TogglePendingMode()
{
    PendingMode = !PendingMode;

    if (PendingMode)
    {
        double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
        double useEntry = (SavedEntry > 0) ? SavedEntry : NormalizeDouble(ask, _Digits);
        if (ObjectFind(0, LINE_ENTRY) < 0)
            MakeHLine(LINE_ENTRY, useEntry, clrDodgerBlue, STYLE_SOLID, 2);
        else
            ObjectSetDouble(0, LINE_ENTRY, OBJPROP_PRICE, useEntry);
        ObjectSetInteger(0, LINE_ENTRY, OBJPROP_TIMEFRAMES, OBJ_ALL_PERIODS);
    }
    else
    {
        if (ObjectFind(0, LINE_ENTRY) >= 0)
        {
            SavedEntry = ObjectGetDouble(0, LINE_ENTRY, OBJPROP_PRICE);
            ObjectSetInteger(0, LINE_ENTRY, OBJPROP_TIMEFRAMES, OBJ_NO_PERIODS);
        }
    }

    UpdateModeButton();
    Recalculate();
    UpdatePanel();
}

void UpdateModeButton()
{
    if (PendingMode)
    {
        ObjectSetString(0,  PRE+"BTN_MODE", OBJPROP_TEXT,    "⏳ Pendente  (clique → Mercado)");
        ObjectSetInteger(0, PRE+"BTN_MODE", OBJPROP_BGCOLOR, C'80,50,10');
        ObjectSetInteger(0, PRE+"BTN_MODE", OBJPROP_COLOR,   C'255,180,60');
    }
    else
    {
        ObjectSetString(0,  PRE+"BTN_MODE", OBJPROP_TEXT,    "⚡ Mercado   (clique → Pendente)");
        ObjectSetInteger(0, PRE+"BTN_MODE", OBJPROP_BGCOLOR, C'10,50,80');
        ObjectSetInteger(0, PRE+"BTN_MODE", OBJPROP_COLOR,   C'80,180,255');
    }
}

//+------------------------------------------------------------------+
//| Linhas                                                           |
//+------------------------------------------------------------------+
void CreateLines()
{
    double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
    double pt  = _Point;

    double useSL = (SavedSL > 0) ? SavedSL : NormalizeDouble(ask - 50*pt,  _Digits);
    double useTP = (SavedTP > 0) ? SavedTP : NormalizeDouble(ask + 100*pt, _Digits);

    if (ObjectFind(0, LINE_SL) < 0) MakeHLine(LINE_SL, useSL, clrTomato,   STYLE_DASH, 2);
    if (ObjectFind(0, LINE_TP) < 0) MakeHLine(LINE_TP, useTP, C'0,200,80', STYLE_DASH, 2);

    if (ObjectFind(0, LINE_ENTRY) < 0)
    {
        double useEntry = (SavedEntry > 0) ? SavedEntry : NormalizeDouble(ask, _Digits);
        MakeHLine(LINE_ENTRY, useEntry, clrDodgerBlue, STYLE_SOLID, 2);
        if (!PendingMode)
            ObjectSetInteger(0, LINE_ENTRY, OBJPROP_TIMEFRAMES, OBJ_NO_PERIODS);
    }

    MakeLineLabel(PRE+"LBL_ENTRY", clrDodgerBlue);
    MakeLineLabel(PRE+"LBL_SL",    clrTomato);
    MakeLineLabel(PRE+"LBL_TP",    C'0,220,90');
}

void MakeHLine(string name, double price, color clr, ENUM_LINE_STYLE style, int width)
{
    ObjectDelete(0, name);
    ObjectCreate(0, name, OBJ_HLINE, 0, 0, price);
    ObjectSetInteger(0, name, OBJPROP_COLOR,      clr);
    ObjectSetInteger(0, name, OBJPROP_STYLE,      style);
    ObjectSetInteger(0, name, OBJPROP_WIDTH,      width);
    ObjectSetInteger(0, name, OBJPROP_SELECTABLE, true);
    ObjectSetInteger(0, name, OBJPROP_SELECTED,   false);
    ObjectSetInteger(0, name, OBJPROP_HIDDEN,     false);
    ObjectSetInteger(0, name, OBJPROP_BACK,       false);
    ObjectSetInteger(0, name, OBJPROP_ZORDER,     200);
}

void MakeLineLabel(string name, color clr)
{
    ObjectCreate(0, name, OBJ_LABEL, 0, 0, 0);
    ObjectSetInteger(0, name, OBJPROP_CORNER,     CORNER_RIGHT_UPPER);
    ObjectSetInteger(0, name, OBJPROP_ANCHOR,     ANCHOR_RIGHT_UPPER);
    ObjectSetInteger(0, name, OBJPROP_XDISTANCE,  InpMarginRight + PanelW + 10);
    ObjectSetInteger(0, name, OBJPROP_YDISTANCE,  0);
    ObjectSetInteger(0, name, OBJPROP_COLOR,      clr);
    ObjectSetInteger(0, name, OBJPROP_FONTSIZE,   9);
    ObjectSetString(0,  name, OBJPROP_FONT,       "Segoe UI");
    ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
    ObjectSetInteger(0, name, OBJPROP_HIDDEN,     true);
    ObjectSetInteger(0, name, OBJPROP_BACK,       false);
    ObjectSetInteger(0, name, OBJPROP_ZORDER,     150);
}

//+------------------------------------------------------------------+
//| Cálculo                                                          |
//|                                                                  |
//| CORREÇÃO XAUUSD: lê sempre a posição ATUAL das linhas no gráfico.|
//| SavedSL/TP eram valores antigos e causavam lote errado.          |
//+------------------------------------------------------------------+
void Recalculate()
{
    double ask    = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
    double entryP = ask;

    if (PendingMode)
    {
        if (ObjectFind(0, LINE_ENTRY) >= 0)
            entryP = ObjectGetDouble(0, LINE_ENTRY, OBJPROP_PRICE);
        else if (SavedEntry > 0)
            entryP = SavedEntry;
    }
    if (entryP == 0) entryP = ask;

    // Lê posição atual das linhas diretamente; SavedSL/TP só como fallback se a linha não existir
    double slP = 0, tpP = 0;
    if (ObjectFind(0, LINE_SL) >= 0)
        slP = ObjectGetDouble(0, LINE_SL, OBJPROP_PRICE);
    if (slP == 0) slP = SavedSL;

    if (ObjectFind(0, LINE_TP) >= 0)
        tpP = ObjectGetDouble(0, LINE_TP, OBJPROP_PRICE);
    if (tpP == 0) tpP = SavedTP;

    // Mantém SavedSL/TP sempre sincronizados
    if (slP != 0) SavedSL = slP;
    if (tpP != 0) SavedTP = tpP;

    if (slP == 0) return;

    double slDist = MathAbs(entryP - slP) / _Point;
    double tpDist = MathAbs(entryP - tpP) / _Point;

    if (slDist < 1.0) { CalcLot=0; StatusMsg="⚠ SL muito próximo"; return; }

    double tickVal  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
    double tickSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
    if (tickVal <= 0 || tickSize <= 0) { CalcLot=0; StatusMsg="⚠ Erro tick value"; return; }

    // Valor monetário (conta) por lote por 1 ponto (_Point) de variação de preço
    double pvpl = (tickVal / tickSize) * _Point;
    if (pvpl <= 0) { CalcLot=0; StatusMsg="⚠ pvpl inválido"; return; }

    double rawLot = RiskUSD / (slDist * pvpl);

    double minLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
    double maxLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
    double lotStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
    int    stepDig = (lotStep >= 1.0) ? 0 : (lotStep >= 0.1 ? 1 : 2);

    double lot = NormalizeDouble(MathFloor(rawLot / lotStep) * lotStep, stepDig);
    lot = MathMax(minLot, MathMin(maxLot, lot));

    CalcLot      = lot;
    CalcSLpts    = slDist;
    CalcTPpts    = tpDist;
    CalcRiskReal = lot * slDist * pvpl;
    CalcReward   = lot * tpDist * pvpl;
    CalcRR       = (slDist > 0) ? tpDist / slDist : 0;
    if (!Blocked) StatusMsg = PendingMode ? "Aguardando pendente" : "Pronto — entrada no mercado";

    UpdateLineLabels(entryP, slP, tpP, lot, slDist, tpDist, pvpl);
}

void UpdateLineLabels(double entryP, double slP, double tpP,
                      double lot, double slDist, double tpDist, double pvpl)
{
    int    chartH = (int)ChartGetInteger(0, CHART_HEIGHT_IN_PIXELS);
    double pMin   = ChartGetDouble(0, CHART_PRICE_MIN);
    double pMax   = ChartGetDouble(0, CHART_PRICE_MAX);
    if (pMax <= pMin) return;
    double pxPP = chartH / (pMax - pMin);
    int    xDist = InpMarginRight + PanelW + 10;

    bool   isBuy  = (slP < entryP);
    string dir    = isBuy ? "BUY" : "SELL";

    int yEntry = MathMax(12, MathMin(chartH-4, (int)((pMax-entryP)*pxPP)));
    int ySL    = MathMax(12, MathMin(chartH-4, (int)((pMax-slP)   *pxPP)));
    int yTP    = MathMax(12, MathMin(chartH-4, (int)((pMax-tpP)   *pxPP)));

    string entryTxt = PendingMode
        ? "✦ ENTRADA ["+dir+"]  "+DoubleToString(entryP,_Digits)
        : "● ENTRADA ["+dir+"]  "+DoubleToString(entryP,_Digits)+"  ← preço atual";
    ObjectSetString(0,  PRE+"LBL_ENTRY", OBJPROP_TEXT,      entryTxt);
    ObjectSetInteger(0, PRE+"LBL_ENTRY", OBJPROP_XDISTANCE, xDist);
    ObjectSetInteger(0, PRE+"LBL_ENTRY", OBJPROP_YDISTANCE, yEntry);
    ObjectSetInteger(0, PRE+"LBL_ENTRY", OBJPROP_TIMEFRAMES,
        PendingMode ? OBJ_NO_PERIODS : OBJ_ALL_PERIODS);

    string txtSL = "✦ STOP  "+DoubleToString(slP,_Digits);
    if (lot>0) txtSL += "   -"+DoubleToString(slDist*_Point,_Digits)+" pts   -$"+DoubleToString(lot*slDist*pvpl,2);
    ObjectSetString(0,  PRE+"LBL_SL", OBJPROP_TEXT,      txtSL);
    ObjectSetInteger(0, PRE+"LBL_SL", OBJPROP_XDISTANCE, xDist);
    ObjectSetInteger(0, PRE+"LBL_SL", OBJPROP_YDISTANCE, ySL);

    string txtTP = "✦ TAKE  "+DoubleToString(tpP,_Digits);
    if (lot>0) txtTP += "   +"+DoubleToString(tpDist*_Point,_Digits)+" pts   +$"+DoubleToString(lot*tpDist*pvpl,2);
    ObjectSetString(0,  PRE+"LBL_TP", OBJPROP_TEXT,      txtTP);
    ObjectSetInteger(0, PRE+"LBL_TP", OBJPROP_XDISTANCE, xDist);
    ObjectSetInteger(0, PRE+"LBL_TP", OBJPROP_YDISTANCE, yTP);
}

//+------------------------------------------------------------------+
//| Minimizar / Expandir                                             |
//+------------------------------------------------------------------+
string HideOnMin[] = {
    "L_BAL","V_BAL",
    "DIV1","L_HIST","L_WINS","V_WINS","L_LOSS","V_LOSS","L_WINRATE","V_WINRATE",
    "DIV2","L_LOT","V_LOT","L_RR","V_RR",
    "DIV3","L_RISK","EDIT_RISK","L_RISK2","L_MAXTR","EDIT_MAXTR","L_MAXTR2",
    "BTN_UPDATE","L_TR","V_TR","BTN_MODE","STATUS_BG","STATUS","BODY_BG"
};

void ApplyMinimize()
{
    int n = ArraySize(HideOnMin);
    for (int i=0; i<n; i++) ObjHide(PRE+HideOnMin[i]);
    int totalH = TitleH + 6 + BtnH + 10;
    ObjectSetInteger(0, PRE+"BG", OBJPROP_YSIZE, totalH);
    int bY = PanelY + TitleH + 6;
    ObjMove(PRE+"BTN_BG",   PanelX,       PanelY+TitleH+2, PanelW, BtnH+8);
    ObjMove(PRE+"BUY_BTN",  PanelX+8,                  bY, BtnW,   BtnH);
    ObjMove(PRE+"SELL_BTN", PanelX+8+BtnW+BtnGap,      bY, BtnW,   BtnH);
    ObjMove(PRE+"CLOSE_BTN",PanelX+8+(BtnW+BtnGap)*2,  bY, BtnW,   BtnH);
    ObjectSetString(0, PRE+"BTN_MINIMIZE", OBJPROP_TEXT, "▼ Expandir");
}

void ApplyExpand()
{
    int n = ArraySize(HideOnMin);
    for (int i=0; i<n; i++) ObjShow(PRE+HideOnMin[i]);
    ObjectSetInteger(0, PRE+"BG", OBJPROP_YSIZE, FullPanelH);
    int bY = PanelY + FullBtnY;
    ObjMove(PRE+"BTN_BG",   PanelX,                    PanelY+FullBtnY-4, PanelW, BtnH+14);
    ObjMove(PRE+"BUY_BTN",  PanelX+8,                  bY, BtnW, BtnH);
    ObjMove(PRE+"SELL_BTN", PanelX+8+BtnW+BtnGap,      bY, BtnW, BtnH);
    ObjMove(PRE+"CLOSE_BTN",PanelX+8+(BtnW+BtnGap)*2,  bY, BtnW, BtnH);
    ObjectSetString(0, PRE+"BTN_MINIMIZE", OBJPROP_TEXT, "▲ Minimizar");
}

//+------------------------------------------------------------------+
//| Painel                                                           |
//+------------------------------------------------------------------+
void CreatePanel()
{
    int x=PanelX, y=PanelY;
    int lx=x+12, rx=x+PanelW-10, ly=y+TitleH+8, lh=24;

    Rect(PRE+"BG",       x,y, PanelW,30, C'12,17,40',235);
    Rect(PRE+"TITLE_BG", x,y, PanelW,TitleH, C'6,12,60',255);
    Lbl(PRE+"TITLE","⠿ RISK MANAGER", x+PanelW/2-10, y+14, clrWhite, 9, ANCHOR_CENTER);
    Btn(PRE+"BTN_MINIMIZE","▲ Minimizar", x+PanelW-88, y+4, 84,20, C'20,40,100',clrWhite,7);

    Rect(PRE+"BODY_BG", x,y+TitleH, PanelW,10, C'12,17,40',0);

    Lbl(PRE+"L_BAL","Saldo:", lx,ly,C'130,155,210',8);
    Lbl(PRE+"V_BAL","---",    rx,ly,clrWhite,8,ANCHOR_RIGHT_UPPER); ly+=lh;

    Rect(PRE+"DIV1",x+8,ly-2,PanelW-16,1,C'40,60,140',180); ly+=4;
    Lbl(PRE+"L_HIST",   "Histórico (conta):", lx,ly,C'130,155,210',8); ly+=lh;
    Lbl(PRE+"L_WINS",   "  Vitórias:", lx,ly,C'80,220,100', 8); Lbl(PRE+"V_WINS",   "---",rx,ly,C'80,220,100', 8,ANCHOR_RIGHT_UPPER); ly+=lh;
    Lbl(PRE+"L_LOSS",   "  Derrotas:", lx,ly,C'255,100,100',8); Lbl(PRE+"V_LOSS",   "---",rx,ly,C'255,100,100',8,ANCHOR_RIGHT_UPPER); ly+=lh;
    Lbl(PRE+"L_WINRATE","  Winrate:",  lx,ly,C'255,210,0',  8); Lbl(PRE+"V_WINRATE","---",rx,ly,C'255,210,0',  8,ANCHOR_RIGHT_UPPER); ly+=lh;

    Rect(PRE+"DIV2",x+8,ly,PanelW-16,1,C'40,60,140',180); ly+=6;
    Lbl(PRE+"L_LOT","Lote calculado:",lx,ly,clrYellow,     9); Lbl(PRE+"V_LOT","---",rx,ly,clrYellow,9,ANCHOR_RIGHT_UPPER); ly+=lh;
    Lbl(PRE+"L_RR", "R:R:",           lx,ly,C'200,200,200',8); Lbl(PRE+"V_RR", "---",rx,ly,clrWhite, 8,ANCHOR_RIGHT_UPPER); ly+=lh+2;

    Rect(PRE+"DIV3",x+8,ly,PanelW-16,1,C'40,60,140',180); ly+=8;
    Lbl(PRE+"L_RISK", "Risco por trade (USD):",lx,ly,C'255,160,60', 8); ly+=18;
    Edit(PRE+"EDIT_RISK",  lx,ly,90,22,DoubleToString(RiskUSD,2),C'255,160,60');
    Lbl(PRE+"L_RISK2","USD",lx+95,ly+4,C'255,160,60',8); ly+=30;

    Lbl(PRE+"L_MAXTR","Trades no dia (máx):",lx,ly,C'130,155,210',8); ly+=18;
    Edit(PRE+"EDIT_MAXTR", lx,ly,90,22,IntegerToString(MaxTrades),C'130,180,255');
    Lbl(PRE+"L_MAXTR2","/ dia",lx+95,ly+4,C'130,155,210',8); ly+=30;

    Btn(PRE+"BTN_UPDATE","↺  ATUALIZAR",x+8,ly,PanelW-16,26,C'30,60,120',clrWhite,9); ly+=34;

    Lbl(PRE+"L_TR","Trades hoje:",lx,ly,C'130,155,210',8);
    Lbl(PRE+"V_TR","---",         rx,ly,clrWhite,       8,ANCHOR_RIGHT_UPPER); ly+=lh;

    Btn(PRE+"BTN_MODE","⚡ Mercado   (clique → Pendente)",
        x+8,ly,PanelW-16,24,C'10,50,80',C'80,180,255',8); ly+=30;

    Rect(PRE+"STATUS_BG",x,ly+2,PanelW,22,C'6,12,60',220);
    Lbl(PRE+"STATUS",StatusMsg,x+PanelW/2,ly+13,clrLightGreen,7,ANCHOR_CENTER); ly+=24;

    int bY = ly+6;
    FullBtnY = bY - y;
    Rect(PRE+"BTN_BG",  x,ly+2,PanelW,BtnH+14,C'8,14,35',240);
    Btn(PRE+"BUY_BTN",  "▲  BUY",  x+8,           bY,BtnW,BtnH,C'0,155,65', clrWhite,10);
    Btn(PRE+"SELL_BTN", "▼  SELL", x+8+BtnW+BtnGap,    bY,BtnW,BtnH,C'185,30,30',clrWhite,10);
    Btn(PRE+"CLOSE_BTN","✕ Fechar",x+8+(BtnW+BtnGap)*2,bY,BtnW,BtnH,C'55,55,70', clrWhite, 9);
    ly += BtnH + 14;

    FullPanelH = ly - y;
    ObjectSetInteger(0, PRE+"BG", OBJPROP_YSIZE, FullPanelH);
}

void UpdatePanel()
{
    double bal  = AccountInfoDouble(ACCOUNT_BALANCE);
    int    tot  = TotalWins+TotalLosses;
    double wr   = (tot>0)?(100.0*TotalWins/tot):0;
    int    left = MathMax(0,MaxTrades-DailyTrades);

    ObjTxt(PRE+"V_BAL",    "$"+DoubleToString(bal,2));
    ObjTxt(PRE+"V_WINS",   IntegerToString(TotalWins)+" vitórias");
    ObjTxt(PRE+"V_LOSS",   IntegerToString(TotalLosses)+" derrotas");
    ObjTxt(PRE+"V_WINRATE",DoubleToString(wr,1)+"%  ("+IntegerToString(tot)+" trades)");
    ObjTxt(PRE+"V_LOT",    CalcLot>0?DoubleToString(CalcLot,2):"---");
    ObjTxt(PRE+"V_RR",     CalcLot>0?"1 : "+DoubleToString(CalcRR,2):"---");
    ObjTxt(PRE+"V_TR",     IntegerToString(DailyTrades)+" / "+IntegerToString(MaxTrades)+
                           "  ("+IntegerToString(left)+" restantes)");
    ObjTxt(PRE+"STATUS",   StatusMsg);

    color sc=Blocked?clrTomato:(left==0?clrOrange:clrLightGreen);
    ObjectSetInteger(0,PRE+"STATUS",OBJPROP_COLOR,sc);
    bool ok=!Blocked&&left>0&&CalcLot>0;
    ObjectSetInteger(0,PRE+"BUY_BTN", OBJPROP_BGCOLOR,ok?C'0,155,65' :C'15,55,25');
    ObjectSetInteger(0,PRE+"SELL_BTN",OBJPROP_BGCOLOR,ok?C'185,30,30':C'65,15,15');
}

//+------------------------------------------------------------------+
//| Trade                                                            |
//+------------------------------------------------------------------+
void ExecuteTrade(ENUM_ORDER_TYPE ot)
{
    if (Blocked){Alert("🚫 Bloqueado: "+StatusMsg); return;}
    if (DailyTrades>=MaxTrades){Blocked=true;StatusMsg="Limite atingido";Alert("🚫 Limite de "+IntegerToString(MaxTrades)+" trades/dia!");UpdatePanel();return;}
    if (CalcLot<=0){Alert("❌ Lote inválido. Ajuste as linhas SL/TP."); return;}

    double ask  = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
    double bid  = SymbolInfoDouble(_Symbol, SYMBOL_BID);
    double slP  = NormalizeDouble(SavedSL, _Digits);
    double tpP  = NormalizeDouble(SavedTP, _Digits);
    string cmt  = "RM|R$"+DoubleToString(RiskUSD,0);
    bool   ok   = false;

    if (!PendingMode)
    {
        if (ot==ORDER_TYPE_BUY)
        {
            if (slP>=ask){Alert("❌ BUY: SL deve estar ABAIXO do ask ("+DoubleToString(ask,_Digits)+")."); return;}
            if (tpP<=ask){Alert("❌ BUY: TP deve estar ACIMA do ask ("+DoubleToString(ask,_Digits)+").");  return;}
        }
        else
        {
            if (slP<=bid){Alert("❌ SELL: SL deve estar ACIMA do bid ("+DoubleToString(bid,_Digits)+")."); return;}
            if (tpP>=bid){Alert("❌ SELL: TP deve estar ABAIXO do bid ("+DoubleToString(bid,_Digits)+")."); return;}
        }
        ok = Trade.PositionOpen(_Symbol, ot, CalcLot, (ot==ORDER_TYPE_BUY)?ask:bid, slP, tpP, cmt);

        // Mercado: incrementa direto pois o deal entra no histórico imediatamente
        if (ok) DailyTrades++;
    }
    else
    {
        double entryP = NormalizeDouble(SavedEntry, _Digits);
        if (entryP==0){Alert("❌ Defina a linha de entrada (azul)."); return;}

        if (ot==ORDER_TYPE_BUY)
        {
            if (slP>=entryP){Alert("❌ BUY pendente: SL abaixo da entrada."); return;}
            if (tpP<=entryP){Alert("❌ BUY pendente: TP acima da entrada.");  return;}
        }
        else
        {
            if (slP<=entryP){Alert("❌ SELL pendente: SL acima da entrada."); return;}
            if (tpP>=entryP){Alert("❌ SELL pendente: TP abaixo da entrada."); return;}
        }

        ENUM_ORDER_TYPE pt;
        if (ot==ORDER_TYPE_BUY)
            pt = (entryP>ask) ? ORDER_TYPE_BUY_STOP : ORDER_TYPE_BUY_LIMIT;
        else
            pt = (entryP<bid) ? ORDER_TYPE_SELL_STOP : ORDER_TYPE_SELL_LIMIT;

        ok = Trade.OrderOpen(_Symbol, pt, CalcLot, 0, entryP, slP, tpP, ORDER_TIME_GTC, 0, cmt);
        // Pendente: NÃO incrementa aqui.
        // CountTodayTrades() no OnTick só contará quando/se a ordem for executada
        // e aparecer no histórico como DEAL_ENTRY_IN.
        // Se for cancelada antes de ser batida → nunca entra no histórico → não conta.
    }

    StatusMsg = ok ? (ot==ORDER_TYPE_BUY?"✔ BUY":"✔ SELL")
                     +" Lot:"+DoubleToString(CalcLot,2)
                     +" R:$"+DoubleToString(CalcRiskReal,2)
                   : "❌ "+Trade.ResultRetcodeDescription();
    Print(StatusMsg); UpdatePanel(); ChartRedraw();
}

void CloseAll()
{
    for(int i=PositionsTotal()-1;i>=0;i--)
    {
        ulong t=PositionGetTicket(i);
        if(!PositionSelectByTicket(t))continue;
        if(PositionGetString(POSITION_SYMBOL)!=_Symbol)continue;
        if((ulong)PositionGetInteger(POSITION_MAGIC)!=InpMagicNumber)continue;
        Trade.PositionClose(t);
    }
    StatusMsg="Posições fechadas"; UpdatePanel();
}

void BlockManualTrades()
{
    if(!InpBlockManual)return;
    for(int i=PositionsTotal()-1;i>=0;i--){ulong t=PositionGetTicket(i);if(!PositionSelectByTicket(t)||PositionGetString(POSITION_SYMBOL)!=_Symbol)continue;if((ulong)PositionGetInteger(POSITION_MAGIC)!=InpMagicNumber)Trade.PositionClose(t);}
    for(int i=OrdersTotal()-1;i>=0;i--){ulong t=OrderGetTicket(i);if(!OrderSelect(t)||OrderGetString(ORDER_SYMBOL)!=_Symbol)continue;if((ulong)OrderGetInteger(ORDER_MAGIC)!=InpMagicNumber)Trade.OrderDelete(t);}
}

void CheckDailyLoss()
{
    if(InpMaxDailyLossUSD<=0)return;
    if(DailyStartBal-AccountInfoDouble(ACCOUNT_BALANCE)>=InpMaxDailyLossUSD&&!Blocked){Blocked=true;StatusMsg="🛑 Perda diária!";CloseAll();Alert("🛑 Perda máx atingida!");}
}

void CheckDailyReset()
{
    datetime mid=GetTodayMidnight();
    if(mid>DailyReset){DailyReset=mid;DailyTrades=0;DailyStartBal=AccountInfoDouble(ACCOUNT_BALANCE);Blocked=false;StatusMsg="✅ Novo dia";LoadHistory();}
}

void LoadHistory()
{
    TotalWins=0; TotalLosses=0;
    if(!HistorySelect(0,TimeCurrent()))return;
    int total=HistoryDealsTotal();
    for(int i=0;i<total;i++)
    {
        ulong t=HistoryDealGetTicket(i);
        if((ENUM_DEAL_ENTRY)HistoryDealGetInteger(t,DEAL_ENTRY)!=DEAL_ENTRY_OUT)continue;
        ENUM_DEAL_TYPE dtype=(ENUM_DEAL_TYPE)HistoryDealGetInteger(t,DEAL_TYPE);
        if(dtype!=DEAL_TYPE_BUY&&dtype!=DEAL_TYPE_SELL)continue;
        double p=HistoryDealGetDouble(t,DEAL_PROFIT);
        if(p>0)TotalWins++; else if(p<0)TotalLosses++;
    }
}

//+------------------------------------------------------------------+
//| Conta trades EXECUTADOS hoje (todos os símbolos, magic number)   |
//|                                                                  |
//| FIX 1: sem filtro por _Symbol — não zera ao mudar de par.        |
//| FIX 2: baseado 100% no histórico — pendente cancelada = 0.       |
//+------------------------------------------------------------------+
void CountTodayTrades()
{
    DailyTrades = 0;
    if (!HistorySelect(GetTodayMidnight(), TimeCurrent())) return;
    int total = HistoryDealsTotal();
    for (int i = 0; i < total; i++)
    {
        ulong t = HistoryDealGetTicket(i);
        if ((ulong)HistoryDealGetInteger(t, DEAL_MAGIC) != InpMagicNumber) continue;
        if ((ENUM_DEAL_ENTRY)HistoryDealGetInteger(t, DEAL_ENTRY) != DEAL_ENTRY_IN) continue;
        ENUM_DEAL_TYPE dtype = (ENUM_DEAL_TYPE)HistoryDealGetInteger(t, DEAL_TYPE);
        if (dtype != DEAL_TYPE_BUY && dtype != DEAL_TYPE_SELL) continue;
        DailyTrades++;
    }
}

//+------------------------------------------------------------------+
//| Helpers visuais                                                  |
//+------------------------------------------------------------------+
void Rect(string n,int x,int y,int w,int h,color c,int a=200)
{
    ObjectCreate(0,n,OBJ_RECTANGLE_LABEL,0,0,0);
    ObjectSetInteger(0,n,OBJPROP_XDISTANCE,x); ObjectSetInteger(0,n,OBJPROP_YDISTANCE,y);
    ObjectSetInteger(0,n,OBJPROP_XSIZE,w);      ObjectSetInteger(0,n,OBJPROP_YSIZE,h);
    ObjectSetInteger(0,n,OBJPROP_BGCOLOR,c);    ObjectSetInteger(0,n,OBJPROP_BORDER_TYPE,BORDER_FLAT);
    ObjectSetInteger(0,n,OBJPROP_CORNER,CORNER_LEFT_UPPER);
    ObjectSetInteger(0,n,OBJPROP_BACK,false);   ObjectSetInteger(0,n,OBJPROP_SELECTABLE,false);
    ObjectSetInteger(0,n,OBJPROP_HIDDEN,true);  ObjectSetInteger(0,n,OBJPROP_ZORDER,1);
}
void Lbl(string n,string txt,int x,int y,color c,int fs=8,ENUM_ANCHOR_POINT anc=ANCHOR_LEFT_UPPER)
{
    ObjectCreate(0,n,OBJ_LABEL,0,0,0);
    ObjectSetInteger(0,n,OBJPROP_XDISTANCE,x);  ObjectSetInteger(0,n,OBJPROP_YDISTANCE,y);
    ObjectSetInteger(0,n,OBJPROP_COLOR,c);       ObjectSetInteger(0,n,OBJPROP_FONTSIZE,fs);
    ObjectSetString(0,n,OBJPROP_FONT,"Segoe UI");ObjectSetString(0,n,OBJPROP_TEXT,txt);
    ObjectSetInteger(0,n,OBJPROP_CORNER,CORNER_LEFT_UPPER);
    ObjectSetInteger(0,n,OBJPROP_ANCHOR,anc);    ObjectSetInteger(0,n,OBJPROP_SELECTABLE,false);
    ObjectSetInteger(0,n,OBJPROP_HIDDEN,true);   ObjectSetInteger(0,n,OBJPROP_BACK,false);
    ObjectSetInteger(0,n,OBJPROP_ZORDER,2);
}
void Btn(string n,string txt,int x,int y,int w,int h,color bg,color fg,int fs=9)
{
    ObjectCreate(0,n,OBJ_BUTTON,0,0,0);
    ObjectSetInteger(0,n,OBJPROP_XDISTANCE,x);  ObjectSetInteger(0,n,OBJPROP_YDISTANCE,y);
    ObjectSetInteger(0,n,OBJPROP_XSIZE,w);       ObjectSetInteger(0,n,OBJPROP_YSIZE,h);
    ObjectSetInteger(0,n,OBJPROP_BGCOLOR,bg);    ObjectSetInteger(0,n,OBJPROP_COLOR,fg);
    ObjectSetInteger(0,n,OBJPROP_FONTSIZE,fs);   ObjectSetString(0,n,OBJPROP_FONT,"Segoe UI");
    ObjectSetString(0,n,OBJPROP_TEXT,txt);       ObjectSetInteger(0,n,OBJPROP_CORNER,CORNER_LEFT_UPPER);
    ObjectSetInteger(0,n,OBJPROP_SELECTABLE,false);ObjectSetInteger(0,n,OBJPROP_HIDDEN,true);
    ObjectSetInteger(0,n,OBJPROP_ZORDER,3);
}
void Edit(string n,int x,int y,int w,int h,string val,color clr)
{
    ObjectCreate(0,n,OBJ_EDIT,0,0,0);
    ObjectSetInteger(0,n,OBJPROP_XDISTANCE,x);  ObjectSetInteger(0,n,OBJPROP_YDISTANCE,y);
    ObjectSetInteger(0,n,OBJPROP_XSIZE,w);       ObjectSetInteger(0,n,OBJPROP_YSIZE,h);
    ObjectSetString(0,n,OBJPROP_TEXT,val);       ObjectSetInteger(0,n,OBJPROP_COLOR,clr);
    ObjectSetInteger(0,n,OBJPROP_BGCOLOR,C'20,25,55');
    ObjectSetInteger(0,n,OBJPROP_BORDER_COLOR,clr);ObjectSetInteger(0,n,OBJPROP_FONTSIZE,9);
    ObjectSetString(0,n,OBJPROP_FONT,"Segoe UI");ObjectSetInteger(0,n,OBJPROP_CORNER,CORNER_LEFT_UPPER);
    ObjectSetInteger(0,n,OBJPROP_ALIGN,ALIGN_CENTER);
    ObjectSetInteger(0,n,OBJPROP_SELECTABLE,false);ObjectSetInteger(0,n,OBJPROP_HIDDEN,true);
    ObjectSetInteger(0,n,OBJPROP_ZORDER,3);
}
void ObjTxt(string n,string txt){ObjectSetString(0,n,OBJPROP_TEXT,txt);}
void ObjHide(string n){if(ObjectFind(0,n)>=0)ObjectSetInteger(0,n,OBJPROP_TIMEFRAMES,OBJ_NO_PERIODS);}
void ObjShow(string n){if(ObjectFind(0,n)>=0)ObjectSetInteger(0,n,OBJPROP_TIMEFRAMES,OBJ_ALL_PERIODS);}
void ObjMove(string n,int x,int y,int w,int h){if(ObjectFind(0,n)<0)return;ObjectSetInteger(0,n,OBJPROP_XDISTANCE,x);ObjectSetInteger(0,n,OBJPROP_YDISTANCE,y);ObjectSetInteger(0,n,OBJPROP_XSIZE,w);ObjectSetInteger(0,n,OBJPROP_YSIZE,h);}
//+------------------------------------------------------------------+