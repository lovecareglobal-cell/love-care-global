import 'package:flutter/material.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:image_picker/image_picker.dart';

/// AUDITORS PAGE - replaces HR withdrawals page, same class name so
/// existing navigation/imports keep working unchanged.
/// Live ledger: auditorLedger in Realtime Database.
/// Income - Confirmed Expenses = Profit
/// Split: Asabere Peter 50%, Earnest Ofusuhene 25%, Mawunya Patricia 25%
/// Receipts uploaded to Firebase Storage: auditorReceipts/
class HRPageScreen extends StatefulWidget {
  const HRPageScreen({super.key});
  @override State<HRPageScreen> createState()=>_HRPageScreenState();
}
typedef HRWithdrawalsPage = HRPageScreen;
typedef AuditorsPage = HRPageScreen;

class _HRPageScreenState extends State<HRPageScreen>{
  final _db=FirebaseDatabase.instance.ref('auditorLedger');
  String _filter='all';
  String _period='all';
  final Map<String,Map<String,dynamic>> _bookings={};
  @override void initState(){super.initState();_listenBookings();}
  String _normId(String v)=>v.trim().replaceAll(RegExp(r'[^A-Za-z0-9_-]'),'_');
  double _num(dynamic v)=>v is num?v.toDouble():double.tryParse('${v??0}'.replaceAll(',',''))??0;
  String _bStatus(Map b){var x='${b['status']??''}'.toLowerCase().trim().replaceAll(' ','_').replaceAll('&','and');
    if(['cash_paid','cash_confirmed','cash_and_rated','cash_rated'].contains(x))return 'cash_confirmed';
    if(['cash_received_by_nurse','nurse_received_cash'].contains(x))return 'cash_received_by_nurse';
    if(['complete','completed','done'].contains(x))return 'completed'; return x;}
  bool _successful(Map b)=>['cash_confirmed','cash_received_by_nurse','completed'].contains(_bStatus(b))||b['cashConfirmed']==true;
  void _mergeBooking(String key,Map raw,String source){
    final m=Map<String,dynamic>.from(raw);
    final id=_normId('${m['bookingId']??m['key']??m['id']??key}');
    if(id.isEmpty)return;
    if(source=='central'&&m['amount']!=null){m['_centralCash']=m['amount'];m.remove('amount');}
    final old=_bookings[id]??<String,dynamic>{};
    final merged={...old,...m,'bookingId':id};
    // keep most advanced status
    int rank(String x)=>_successful({'status':x})?5:x.contains('work')?4:x=='arrived'?3:x=='accepted'?2:1;
    if(rank('${old['status']??''}')>rank('${m['status']??''}'))merged['status']=old['status'];
    if(old['cashConfirmed']==true)merged['cashConfirmed']=true;
    if(mounted)setState(()=>_bookings[id]=merged);
  }
  void _listenBookings(){
    FirebaseDatabase.instance.ref('bookings').onValue.listen((e){final v=e.snapshot.value;if(v is Map)v.forEach((k,val){if(val is Map)_mergeBooking('$k',val,'central');});});
    FirebaseDatabase.instance.ref('ceoBookings').onValue.listen((e){final v=e.snapshot.value;if(v is Map)v.forEach((k,val){if(val is Map)_mergeBooking('$k',val,'ceo');});});
    FirebaseFirestore.instance.collection('ceoBookings').snapshots().listen((snap){for(final d in snap.docs)_mergeBooking(d.id,d.data(),'fsceo');});
    FirebaseFirestore.instance.collectionGroup('bookings').snapshots().listen((snap){for(final d in snap.docs)_mergeBooking(d.id,d.data(),'full');});
    FirebaseFirestore.instance.collectionGroup('offers').snapshots().listen((snap){for(final d in snap.docs)_mergeBooking(d.id,d.data(),'full');});
  }
  double _bTotal(Map b){final t=_num(b['totalAmount']??b['total']??b['grandTotal']);if(t>0)return t;
    final cash=_num(b['_centralCash']??b['nurseCash']??b['payLater']);return cash>0?cash/0.8:0;}
  double _bNurse(Map b){final c=_num(b['nurseCash']??b['nurseCashAmount']??b['payLater']??b['_centralCash']);return c>0?c:_bTotal(b)*0.8;}
  double _bCeo(Map b){final f=_num(b['ceoFee']);if(f>0)return f;final t=_bTotal(b);return t>0?t-_bNurse(b):0;}
  int _bTime(Map b){for(final k in ['completedAt','cashConfirmedAt','ratedAt','updatedAt','createdAt','startAt','date']){final v=b[k];
    if(v is num)return v>100000000000?v.toInt():v.toInt()*1000;
    if(v is Timestamp)return v.millisecondsSinceEpoch;
    final d=DateTime.tryParse('${v??''}');if(d!=null)return d.millisecondsSinceEpoch;}return 0;}
  double _amt(Map m)=> (m['amount'] is num)?(m['amount'] as num).toDouble():double.tryParse('${m['amount']??0}')??0;
  bool _inPeriod(Map m){
    if(_period=='all') return true;
    final t=m['createdAt'] is num?(m['createdAt'] as num).toInt():0;
    final d=DateTime.fromMillisecondsSinceEpoch(t), n=DateTime.now();
    return _period=='month' ? (d.year==n.year&&d.month==n.month) : d.year==n.year;
  }
  void _toast(String s)=>ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(s)));

  Future<void> _add(String type)async{
    final title=TextEditingController(), amount=TextEditingController(), note=TextEditingController(), category=TextEditingController(text:type=='income'?'Booking income':'Operations');
    XFile? receipt; String receiptName='';
    await showDialog(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,setS)=>AlertDialog(
      title:Text(type=='income'?'Add Income':'Add Expense'),
      content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        TextField(controller:title,decoration:const InputDecoration(labelText:'Title *')),
        TextField(controller:category,decoration:const InputDecoration(labelText:'Category')),
        TextField(controller:amount,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:const InputDecoration(labelText:'Amount GHS *',prefixText:'GHS ')),
        TextField(controller:note,decoration:const InputDecoration(labelText:'Note / paid by / received from')),
        const SizedBox(height:12),
        OutlinedButton.icon(icon:const Icon(Icons.receipt_long),label:Text(receipt==null?'Upload Receipt Photo':'Receipt: $receiptName'),
          onPressed:()async{final x=await ImagePicker().pickImage(source:ImageSource.gallery,imageQuality:80); if(x!=null)setS((){receipt=x;receiptName=x.name;});}),
        if(type=='expense')const Padding(padding:EdgeInsets.only(top:8),child:Text('Expense starts PENDING. It only reduces profit after Confirm, receipt checked.',style:TextStyle(fontSize:12))),
      ])),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Cancel')),
      ElevatedButton(onPressed:()async{
        final a=double.tryParse(amount.text.trim())??0;
        if(title.text.trim().isEmpty||a<=0){_toast('Enter title and amount');return;}
        Navigator.pop(ctx); _toast('Saving...');
        String url='';
        final ref=_db.push();
        if(receipt!=null){
          final bytes=await receipt!.readAsBytes();
          final sref=FirebaseStorage.instance.ref('auditorReceipts/${ref.key}_${receipt!.name}');
          await sref.putData(bytes,SettableMetadata(contentType:'image/jpeg'));
          url=await sref.getDownloadURL();
        }
        await ref.set({'type':type,'title':title.text.trim(),'category':category.text.trim(),
          'amount':a,'currency':'GHS','note':note.text.trim(),'receiptUrl':url,
          'status':type=='income'?'confirmed':'pending',
          'createdAt':ServerValue.timestamp});
        _toast('Saved live');
      },child:const Text('Save'))],
    )));
  }

  Future<void> _setStatus(String id,String s)=>_db.child(id).update({'status':s,'confirmedAt':ServerValue.timestamp});
  Future<void> _delete(String id)async{
    final ok=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:const Text('Delete record?'),
      content:const Text('Auditor record will be removed and profit recalculated live.'),
      actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Cancel')),
      ElevatedButton(onPressed:()=>Navigator.pop(c,true),child:const Text('Delete'))]));
    if(ok==true) await _db.child(id).remove();
  }
  void _viewReceipt(String url)=>showDialog(context:context,builder:(c)=>Dialog(child:Column(mainAxisSize:MainAxisSize.min,children:[
    Image.network(url,fit:BoxFit.contain,errorBuilder:(_,__,___)=>const Padding(padding:EdgeInsets.all(24),child:Text('Receipt could not load'))),
    TextButton(onPressed:()=>Navigator.pop(c),child:const Text('Close'))])));

  Widget _stat(String l,double v,Color c)=>Expanded(child:Container(margin:const EdgeInsets.all(4),padding:const EdgeInsets.all(12),
    decoration:BoxDecoration(color:const Color(0xFF1A1633),borderRadius:BorderRadius.circular(14)),
    child:Column(children:[Text(l,style:const TextStyle(color:Color(0xFF9A95B8),fontSize:11,fontWeight:FontWeight.bold)),
      Text('GHS ${v.toStringAsFixed(2)}',style:TextStyle(color:c,fontWeight:FontWeight.bold,fontSize:15))])));

  @override Widget build(BuildContext context){
    return Scaffold(backgroundColor:const Color(0xFF0C0A1E),
      appBar:AppBar(title:const Text('Auditors Page'),backgroundColor:const Color(0xFF1A1633)),
      floatingActionButton:Column(mainAxisSize:MainAxisSize.min,children:[
        FloatingActionButton.extended(heroTag:'inc',onPressed:()=>_add('income'),backgroundColor:Colors.green,icon:const Icon(Icons.add),label:const Text('Income')),
        const SizedBox(height:10),
        FloatingActionButton.extended(heroTag:'exp',onPressed:()=>_add('expense'),backgroundColor:Colors.red,icon:const Icon(Icons.remove),label:const Text('Expense')),
      ]),
      body:StreamBuilder<DatabaseEvent>(stream:_db.onValue,builder:(context,snap){
        if(snap.hasError) return Center(child:Text('Error: ${snap.error}',style:const TextStyle(color:Colors.redAccent)));
        if(!snap.hasData) return const Center(child:CircularProgressIndicator());
        final val=snap.data!.snapshot.value;
        final all=<Map<String,dynamic>>[];
        if(val is Map) val.forEach((k,v){if(v is Map) all.add({'id':k.toString(),...Map<String,dynamic>.from(v)});});
        all.sort((a,b)=>((b['createdAt']??0) as num).compareTo((a['createdAt']??0) as num));
        final period=all.where(_inPeriod).toList();
        double income=0,expenses=0,pendingExp=0;
        for(final m in period){
          if(m['type']=='income'&&m['status']=='confirmed') income+=_amt(m);
          if(m['type']=='expense'&&m['status']=='confirmed') expenses+=_amt(m);
          if(m['type']=='expense'&&m['status']=='pending') pendingExp+=_amt(m);
        }
        final success=_bookings.values.where(_successful).where((b)=>_inPeriod({'createdAt':_bTime(b)})).toList();
        double clientPaid=0,nurseCash=0,ceoIncome=0;
        for(final b in success){clientPaid+=_bTotal(b);nurseCash+=_bNurse(b);ceoIncome+=_bCeo(b);}
        final profit=income+ceoIncome-expenses;
        final auto=(_filter=='all'||_filter=='income'||_filter=='confirmed')?success.map((b)=>{'id':'booking_${b['bookingId']}','type':'income','status':'confirmed','title':'Successful Booking ${b['bookingId']} - ${b['clientName']??''}','category':'Client paid GHS ${_bTotal(b).toStringAsFixed(2)} • Nurse GHS ${_bNurse(b).toStringAsFixed(2)} • Company GHS ${_bCeo(b).toStringAsFixed(2)}','amount':_bCeo(b),'note':'Nurse: ${b['nurseName']??b['selectedNurseName']??''}','createdAt':_bTime(b),'autoBooking':true}).toList():<Map<String,dynamic>>[];
        final list=[...auto,...period.where((m)=>_filter=='all'||m['type']==_filter||m['status']==_filter)];
        list.sort((a,b)=>((b['createdAt']??0) as num).compareTo((a['createdAt']??0) as num));
        return Column(children:[
          Padding(padding:const EdgeInsets.all(8),child:Row(children:[
            for(final p in ['all','month','year']) Padding(padding:const EdgeInsets.only(right:6),
              child:ChoiceChip(label:Text(p=='all'?'All Time':p=='month'?'This Month':'This Year'),
              selected:_period==p,onSelected:(_)=>setState(()=>_period=p)))])),
          Row(children:[_stat('CLIENT PAID (SUCCESS)',clientPaid,Colors.cyanAccent),_stat('NURSE CASH',nurseCash,Colors.orangeAccent)]),
          Row(children:[_stat('COMPANY INCOME CEO FEE + MANUAL',income+ceoIncome,Colors.greenAccent),_stat('CONFIRMED EXPENSES',expenses,Colors.redAccent)]),
          Row(children:[_stat('PENDING EXPENSES',pendingExp,Colors.amber),_stat(profit>=0?'PROFIT':'LOSS',profit,profit>=0?Colors.greenAccent:Colors.redAccent)]),
          Container(margin:const EdgeInsets.all(8),padding:const EdgeInsets.all(14),
            decoration:BoxDecoration(color:const Color(0xFF1A1633),borderRadius:BorderRadius.circular(16),border:Border.all(color:Colors.amber.withOpacity(.4))),
            child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
              const Text('SHAREHOLDER PROFIT SHARE',style:TextStyle(color:Colors.amber,fontWeight:FontWeight.bold)),
              const SizedBox(height:8),
              _share('1st Director - Asabere Peter','50%',profit*0.50),
              _share('2nd Director - Earnest Ofusuhene','25%',profit*0.25),
              _share('Secretary - Mawunya Patricia','25%',profit*0.25),
              const Text('Share is calculation only. Paying a shareholder should be recorded as expense only when actually paid, to avoid double counting.',style:TextStyle(color:Color(0xFF9A95B8),fontSize:11)),
            ])),
          SingleChildScrollView(scrollDirection:Axis.horizontal,child:Row(children:[
            for(final f in ['all','income','expense','pending','confirmed']) Padding(padding:const EdgeInsets.all(4),
              child:ChoiceChip(label:Text(f.toUpperCase()),selected:_filter==f,onSelected:(_)=>setState(()=>_filter=f)))])),
          Expanded(child:list.isEmpty?const Center(child:Text('No auditor records yet. Tap Income or Expense.',style:TextStyle(color:Color(0xFF9A95B8))))
            :ListView.builder(padding:const EdgeInsets.fromLTRB(12,4,12,140),itemCount:list.length,itemBuilder:(_,i){
              final m=list[i]; final isInc=m['type']=='income';
              final date=m['createdAt'] is num?DateTime.fromMillisecondsSinceEpoch((m['createdAt'] as num).toInt()).toString().split('.').first:'';
              return Container(margin:const EdgeInsets.only(bottom:10),padding:const EdgeInsets.all(14),
                decoration:BoxDecoration(color:const Color(0xFF1A1633),borderRadius:BorderRadius.circular(16)),
                child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
                  Row(mainAxisAlignment:MainAxisAlignment.spaceBetween,children:[
                    Expanded(child:Text('${m['title']??''}',style:const TextStyle(color:Colors.white,fontWeight:FontWeight.bold))),
                    Text('${isInc?'+':'-'} GHS ${_amt(m).toStringAsFixed(2)}',style:TextStyle(color:isInc?Colors.greenAccent:Colors.redAccent,fontWeight:FontWeight.bold))]),
                  Text('${m['category']??''} • ${m['status']??''} • $date',style:const TextStyle(color:Color(0xFF9A95B8),fontSize:12)),
                  if('${m['note']??''}'.isNotEmpty) Text('${m['note']}',style:const TextStyle(color:Colors.white70,fontSize:12)),
                  Wrap(spacing:8,children:[
                    if('${m['receiptUrl']??''}'.isNotEmpty) OutlinedButton.icon(icon:const Icon(Icons.receipt_long,size:16),label:const Text('View Receipt'),onPressed:()=>_viewReceipt('${m['receiptUrl']}')),
                    if(m['status']=='pending') ElevatedButton(onPressed:()=>_setStatus('${m['id']}','confirmed'),style:ElevatedButton.styleFrom(backgroundColor:Colors.green),child:const Text('Confirm Expense')),
                    if(m['status']=='pending') OutlinedButton(onPressed:()=>_setStatus('${m['id']}','rejected'),child:const Text('Reject')),
                    if(m['autoBooking']!=true) OutlinedButton(onPressed:()=>_delete('${m['id']}'),child:const Text('Delete',style:TextStyle(color:Colors.redAccent))),
                  ])]));
            })),
        ]);
      }));
  }
  Widget _share(String n,String p,double v)=>Padding(padding:const EdgeInsets.only(bottom:6),
    child:Row(mainAxisAlignment:MainAxisAlignment.spaceBetween,children:[
      Expanded(child:Text('$n ($p)',style:const TextStyle(color:Colors.white))),
      Text('GHS ${v.toStringAsFixed(2)}',style:const TextStyle(color:Colors.greenAccent,fontWeight:FontWeight.bold))]));
}
