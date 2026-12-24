
import 'package:flutter/material.dart';
import 'package:firebase_database/firebase_database.dart';

/// CEO ONLY - opened only after CEO email+password verified in main.dart CEOPasswordGate.
/// Creates staff username + password in ceoAllowedUsers (same node staff_login.dart reads).
class CreateStaffPasswordPage extends StatefulWidget {
  const CreateStaffPasswordPage({super.key});
  @override State<CreateStaffPasswordPage> createState()=>_CreateStaffPasswordPageState();
}
class _CreateStaffPasswordPageState extends State<CreateStaffPasswordPage>{
  final _name=TextEditingController(),_user=TextEditingController(),_phone=TextEditingController(),
        _email=TextEditingController(),_pass=TextEditingController();
  String _role='staff'; bool _busy=false,_show=false; String _msg='';
  final _db=FirebaseDatabase.instance;
  String _key(String u)=>u.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9._-]'),'_');
  Future<void> _save()async{
    final name=_name.text.trim(),user=_user.text.trim().toLowerCase(),pass=_pass.text.trim();
    if(name.isEmpty||user.isEmpty||pass.isEmpty){setState(()=>_msg='Enter Full Name, Username and Staff Password.');return;}
    setState((){_busy=true;_msg='Saving...';});
    try{
      final data={'name':name,'username':user,'phone':_phone.text.trim(),'email':_email.text.trim(),
        'password':pass,'staffPassword':pass,'role':_role,'createdBy':'CEO',
        'createdAt':DateTime.now().millisecondsSinceEpoch};
      await _db.ref('ceoAllowedUsers/${_key(user)}').set(data);
      setState(()=>_msg='✅ Created: $name  Username: $user  Password: $pass  Role: $_role');
      _name.clear();_user.clear();_phone.clear();_email.clear();_pass.clear();
    }catch(e){setState(()=>_msg='Failed: $e');}
    if(mounted)setState(()=>_busy=false);
  }
  Widget _f(String label,TextEditingController c,{bool obscure=false,TextInputType? type})=>Padding(
    padding:const EdgeInsets.only(bottom:12),
    child:TextField(controller:c,obscureText:obscure,keyboardType:type,
      decoration:InputDecoration(labelText:label,border:OutlineInputBorder(borderRadius:BorderRadius.circular(12)),
      suffixIcon:obscure?IconButton(icon:Icon(_show?Icons.visibility:Icons.visibility_off),
        onPressed:()=>setState(()=>_show=!_show)):null)));
  @override Widget build(BuildContext context)=>Scaffold(
    appBar:AppBar(backgroundColor:const Color(0xFF880E4F),foregroundColor:Colors.white,
      title:const Text('CEO: Create Staff Password')),
    body:ListView(padding:const EdgeInsets.all(20),children:[
      const Text('Create username + password for staff. Staff use it in Staff Login.',
        style:TextStyle(fontWeight:FontWeight.bold)),
      const SizedBox(height:16),
      _f('Staff Full Name',_name),
      _f('Username e.g. kwaku.osei',_user),
      _f('Phone Number',_phone,type:TextInputType.phone),
      _f('Email (optional)',_email,type:TextInputType.emailAddress),
      _f('Staff Password',_pass,obscure:!_show),
      DropdownButtonFormField<String>(value:_role,
        decoration:InputDecoration(labelText:'Role',border:OutlineInputBorder(borderRadius:BorderRadius.circular(12))),
        items:const['staff','secretary','director','auditor','ceo'].map((r)=>DropdownMenuItem(value:r,child:Text(r))).toList(),
        onChanged:(v)=>setState(()=>_role=v??'staff')),
      const SizedBox(height:16),
      SizedBox(height:52,child:ElevatedButton(
        style:ElevatedButton.styleFrom(backgroundColor:const Color(0xFF880E4F),foregroundColor:Colors.white),
        onPressed:_busy?null:_save,
        child:Text(_busy?'Saving...':'Create Staff Password',style:const TextStyle(fontWeight:FontWeight.bold)))),
      if(_msg.isNotEmpty)Padding(padding:const EdgeInsets.only(top:14),
        child:Text(_msg,style:TextStyle(color:_msg.startsWith('✅')?Colors.green:Colors.red,fontWeight:FontWeight.bold))),
      const SizedBox(height:24),
      const Text('Existing Staff Access',style:TextStyle(fontSize:18,fontWeight:FontWeight.bold)),
      const SizedBox(height:8),
      StreamBuilder<DatabaseEvent>(stream:_db.ref('ceoAllowedUsers').onValue,builder:(context,snap){
        final v=snap.data?.snapshot.value;
        if(v is! Map||v.isEmpty)return const Text('No staff created yet.');
        final items=v.entries.toList();
        return Column(children:items.map((e){
          final m=e.value is Map?Map<String,dynamic>.from(e.value as Map):<String,dynamic>{};
          return Card(child:ListTile(
            title:Text('${m['name']??e.key}  (${m['role']??'staff'})'),
            subtitle:Text('Username: ${m['username']??''}\nPassword: ${m['password']??m['staffPassword']??''}\nPhone: ${m['phone']??''}'),
            isThreeLine:true,
            trailing:IconButton(icon:const Icon(Icons.delete,color:Colors.red),
              onPressed:()=>_db.ref('ceoAllowedUsers/${e.key}').remove()),
          ));
        }).toList());
      }),
      const SizedBox(height:24),
      const Text('Recent Staff Visits',style:TextStyle(fontSize:18,fontWeight:FontWeight.bold)),
      StreamBuilder<DatabaseEvent>(stream:_db.ref('staffVisits').limitToLast(20).onValue,builder:(context,snap){
        final v=snap.data?.snapshot.value;
        if(v is! Map||v.isEmpty)return const Text('No staff visits yet.');
        final items=v.values.whereType<Map>().toList()
          ..sort((a,b)=>((b['timestamp']??0) as num).compareTo((a['timestamp']??0) as num));
        return Column(children:items.map((m)=>ListTile(
          leading:const Icon(Icons.login),title:Text('${m['name']??''} (${m['username']??''})'),
          subtitle:Text('${m['loginTime']??''}'))).toList());
      }),
    ]));
}
typedef CEOCreateStaffPasswordPage=CreateStaffPasswordPage;
