#include "platform/windows/endpoint_baseline_store.h"
#include <windows.h>
#include <objbase.h>
#include <cstdint>
#include <cstring>
#include <limits>
#include <vector>
namespace micbridge::platform::windows {
namespace {
bool IsHexDigit(wchar_t value) {
    return (value >= L'0' && value <= L'9') ||
           (value >= L'a' && value <= L'f') ||
           (value >= L'A' && value <= L'F');
}
constexpr BYTE kMagic[] = {'M','B','E','P','B','0','0','7'};
constexpr DWORD kMaxBytes = 16 * 1024 * 1024;
constexpr uint32_t kMaxSecurityDescriptorBytes = 64 * 1024;
constexpr uint32_t kMaxTreeKeys = 256;
constexpr uint32_t kMaxTreeValues = 16384;
void Put32(std::vector<BYTE>& b, uint32_t v) {
    for (unsigned i=0;i<4;++i) b.push_back(static_cast<BYTE>((v>>(i*8))&255));
}
bool PutSecurity(std::vector<BYTE>& b, const device::RegistryKeySecuritySnapshot& s) {
    if (s.self_relative_descriptor.size() > kMaxSecurityDescriptorBytes ||
        (!s.captured && !s.self_relative_descriptor.empty())) return false;
    b.push_back(s.captured ? 1 : 0);
    Put32(b, static_cast<uint32_t>(s.self_relative_descriptor.size()));
    b.insert(b.end(), s.self_relative_descriptor.begin(), s.self_relative_descriptor.end());
    return true;
}
void PutString(std::vector<BYTE>& b,const std::wstring& s) {
    Put32(b,static_cast<uint32_t>(s.size()));
    const BYTE* p=reinterpret_cast<const BYTE*>(s.data());
    b.insert(b.end(),p,p+s.size()*sizeof(wchar_t));
}
void PutValue(std::vector<BYTE>& b,const std::optional<device::RegistryValue>& v) {
    b.push_back(v?1:0); if(!v) return;
    b.push_back(v->kind==device::RegistryValueKind::String?1:
                v->kind==device::RegistryValueKind::MultiString?2:3);
    if(v->kind==device::RegistryValueKind::String) PutString(b,v->string_value);
    else if(v->kind==device::RegistryValueKind::MultiString) {
        Put32(b,static_cast<uint32_t>(v->multi_string_value.size()));
        for(const auto& item:v->multi_string_value) PutString(b,item);
    } else {
        Put32(b,v->native_type);
        Put32(b,static_cast<uint32_t>(v->raw_data.size()));
        b.insert(b.end(),v->raw_data.begin(),v->raw_data.end());
        return;
    }
    // Keep the exact original native type and payload even for REG_SZ and
    // REG_MULTI_SZ; decoded text alone is not a byte-exact restore point.
    Put32(b,v->native_type);
    Put32(b,static_cast<uint32_t>(v->raw_data.size()));
    b.insert(b.end(),v->raw_data.begin(),v->raw_data.end());
}
void PutNamedValues(std::vector<BYTE>& b,const std::vector<device::NamedRegistryValue>& values) {
    Put32(b,static_cast<uint32_t>(values.size()));
    for(const auto& item:values) { PutString(b,item.name); PutValue(b,item.value); }
}
bool PutTree(std::vector<BYTE>& b,
             const device::EndpointRegistryTreeSnapshot& tree) {
    if (!tree.captured || tree.fx_properties_keys.size() > kMaxTreeKeys)
        return false;
    b.push_back(1);
    Put32(b, static_cast<uint32_t>(tree.fx_properties_keys.size()));
    for (const auto& node : tree.fx_properties_keys) {
        if (!node.exists || !node.values_captured ||
            node.relative_path.size() > 32768 || node.class_name.size() > 255 ||
            node.values.size() > kMaxTreeValues ||
            !node.security.captured || node.security.self_relative_descriptor.empty())
            return false;
        PutString(b, node.relative_path);
        b.push_back(1);
        PutString(b, node.class_name);
        if (!PutSecurity(b, node.security)) return false;
        b.push_back(1);
        PutNamedValues(b, node.values);
        if (b.size() > kMaxBytes) return false;
    }
    return true;
}
class Reader {
public:
 explicit Reader(const std::vector<BYTE>& b,bool exact_text_bytes):b_(b),exact_text_bytes_(exact_text_bytes){}
 bool U8(BYTE* v){if(!v||p_>=b_.size())return false;*v=b_[p_++];return true;}
 bool U32(uint32_t* v){if(!v||b_.size()-p_<4)return false;*v=0;for(unsigned i=0;i<4;++i)*v|=static_cast<uint32_t>(b_[p_++])<<(i*8);return true;}
 bool Str(std::wstring* s){
  uint32_t n=0;
  if(!s||!U32(&n)||n>32768||
     static_cast<size_t>(n)*sizeof(wchar_t)>b_.size()-p_) return false;
  s->resize(n);
  if(n) std::memcpy(s->data(),b_.data()+p_,static_cast<size_t>(n)*sizeof(wchar_t));
  p_+=static_cast<size_t>(n)*sizeof(wchar_t);
  return true;
 }
 bool Security(device::RegistryKeySecuritySnapshot* s) {
  BYTE captured=0; uint32_t n=0;
  if(!s||!U8(&captured)||captured>1||!U32(&n)||n>kMaxSecurityDescriptorBytes||n>b_.size()-p_) return false;
  if(!captured&&n!=0) return false;
  s->captured=captured!=0;
  s->self_relative_descriptor.assign(b_.begin()+p_,b_.begin()+p_+n);
  p_+=n;
  return true;
 }
 bool Val(std::optional<device::RegistryValue>* v){
  BYTE present=0;if(!v||!U8(&present)||present>1)return false;
  if(!present){v->reset();return true;}
  BYTE k=0;if(!U8(&k)||(k!=1&&k!=2&&k!=3))return false;
  device::RegistryValue x;
  if(k==1){x.kind=device::RegistryValueKind::String;if(!Str(&x.string_value))return false;}
  else if(k==2){x.kind=device::RegistryValueKind::MultiString;uint32_t n=0;if(!U32(&n)||n>4096)return false;for(uint32_t i=0;i<n;++i){std::wstring item;if(!Str(&item))return false;x.multi_string_value.push_back(std::move(item));}}
  else {uint32_t n=0,bytes=0;x.kind=device::RegistryValueKind::Raw;if(!U32(&n)||!U32(&bytes)||bytes>kMaxBytes||bytes>b_.size()-p_)return false;x.native_type=n;x.raw_data.assign(b_.begin()+p_,b_.begin()+p_+bytes);p_+=bytes;}
  if(exact_text_bytes_ && k!=3) {
   uint32_t native=0,bytes=0;
   if(!U32(&native)||!U32(&bytes)||bytes>kMaxBytes||bytes>b_.size()-p_)return false;
   x.native_type=native;x.raw_data.assign(b_.begin()+p_,b_.begin()+p_+bytes);p_+=bytes;
  } else if(k==1) x.native_type=REG_SZ;
  else if(k==2) x.native_type=REG_MULTI_SZ;
  *v=std::move(x);return true;
 }
 bool NamedValues(std::vector<device::NamedRegistryValue>* values) {
  uint32_t count=0;if(!values||!U32(&count)||count>kMaxTreeValues)return false;
  values->clear();values->reserve(count);
  for(uint32_t i=0;i<count;++i){device::NamedRegistryValue item;std::optional<device::RegistryValue> value;if(!Str(&item.name)||!Val(&value)||!value)return false;item.value=std::move(*value);values->push_back(std::move(item));}
  return true;
 }
 bool Tree(device::EndpointRegistryTreeSnapshot* tree) {
  BYTE captured=0; uint32_t count=0;
  if(!tree||!U8(&captured)||captured!=1||!U32(&count)||count>kMaxTreeKeys)return false;
  tree->captured=true; tree->fx_properties_keys.clear(); tree->fx_properties_keys.reserve(count);
  for(uint32_t i=0;i<count;++i) {
   device::RegistryKeyTreeSnapshot node; BYTE exists=0, values_captured=0;
   if(!Str(&node.relative_path)||!U8(&exists)||exists!=1||
      !Str(&node.class_name)||node.class_name.size()>255||
      !Security(&node.security)||!node.security.captured||
      node.security.self_relative_descriptor.empty()||
      !U8(&values_captured)||values_captured!=1||!NamedValues(&node.values)) return false;
   node.exists=true; node.values_captured=true;
   tree->fx_properties_keys.push_back(std::move(node));
  }
  return true;
 }
 bool End()const{return p_==b_.size();}
private: const std::vector<BYTE>& b_;bool exact_text_bytes_=false;size_t p_=0;
};
bool FileFor(const std::wstring& endpoint,std::wstring* path,const std::wstring& dir){
 if(!path||endpoint.size()!=55||endpoint.compare(0,7,L"{0.0.1.")!=0||endpoint[15]!=L'}'||endpoint[16]!=L'.'||endpoint[17]!=L'{')return false;
 // The endpoint instance component and the container GUID together identify
 // the capture endpoint. The GUID alone is shared by multiple endpoints.
 for(size_t i=7;i<15;++i) if(!IsHexDigit(endpoint[i])) return false;
 // Keep baseline identity validation identical to the FxProperties resolver:
 // reject non-canonical GUID punctuation before deriving a state-file path.
 for(size_t i=18;i<endpoint.size();++i) {
  if(i==26||i==31||i==36||i==41) {
   if(endpoint[i]!=L'-') return false;
  } else if(i==54) {
   if(endpoint[i]!=L'}') return false;
  } else if(!IsHexDigit(endpoint[i])) {
   return false;
  }
 }
 GUID id{};if(FAILED(CLSIDFromString(endpoint.substr(17).c_str(),&id)))return false;
 wchar_t guid[40]{};if(!StringFromGUID2(id,guid,40))return false;
 const std::wstring instance=endpoint.substr(7,8);
 *path=dir+L"\\"+instance+L"_"+guid+L".mbbase";return true;
}
bool Decode(const std::vector<BYTE>& b,device::EndpointBaseline* out){
 if(!out||b.size()<sizeof(kMagic)||b.size()>kMaxBytes||
    memcmp(b.data(),kMagic,sizeof(kMagic))!=0)return false;
 std::vector<BYTE> payload(b.begin()+sizeof(kMagic),b.end());
 Reader r(payload,true); BYTE exists=0;
 device::EndpointBaseline x;
 if(!r.U8(&exists)||exists>1)return false;
 x.fx_key_existed=exists!=0;
 if(!r.Str(&x.fx_key_class)||x.fx_key_class.size()>255 ||
    (x.fx_key_existed != !x.fx_key_class.empty())) return false;
 if(!r.Security(&x.device_key_security)||!r.Security(&x.fx_key_security)||
    !r.Val(&x.endpoint_effect)||!r.Val(&x.association)||!r.Val(&x.composite_fx)||
    !r.NamedValues(&x.fx_values)||!r.U8(&exists)||exists>1)return false;
 x.fx_values_captured=exists!=0;
 if(!r.Tree(&x.registry_tree)||!r.End())return false;
 if(!x.fx_values_captured || x.fx_key_existed !=
    !x.registry_tree.fx_properties_keys.empty())return false;
 const device::RegistryKeyTreeSnapshot* root=nullptr;
 for(const auto& node:x.registry_tree.fx_properties_keys) {
  if(node.relative_path.empty()) {
   if(root) return false;
   root=&node;
  }
 }
 if(x.fx_key_existed != (root != nullptr) ||
    (root && (!root->exists || root->class_name != x.fx_key_class))) return false;
 if((x.endpoint_effect&&x.endpoint_effect->kind!=device::RegistryValueKind::String)||
    (x.association&&x.association->kind!=device::RegistryValueKind::String)||
    (x.composite_fx&&x.composite_fx->kind!=device::RegistryValueKind::MultiString))return false;
 *out=std::move(x);return true;
}
}
FileEndpointBaselineStore::FileEndpointBaselineStore(std::wstring dir):state_directory_(std::move(dir)){}
bool FileEndpointBaselineStore::Load(const std::wstring& id,std::optional<device::EndpointBaseline>* out){
 if(!out)return false;out->reset();std::wstring path;if(!FileFor(id,&path,state_directory_))return false;
 HANDLE h=CreateFileW(path.c_str(),GENERIC_READ,FILE_SHARE_READ,nullptr,OPEN_EXISTING,FILE_ATTRIBUTE_NORMAL,nullptr);
 if(h==INVALID_HANDLE_VALUE){const DWORD error=GetLastError();return error==ERROR_FILE_NOT_FOUND||error==ERROR_PATH_NOT_FOUND;}
 LARGE_INTEGER n{};if(!GetFileSizeEx(h,&n)||n.QuadPart<0||n.QuadPart>kMaxBytes){CloseHandle(h);return false;}
 std::vector<BYTE>b(static_cast<size_t>(n.QuadPart));DWORD got=0;BOOL ok=b.empty()||(ReadFile(h,b.data(),static_cast<DWORD>(b.size()),&got,nullptr)&&got==b.size());CloseHandle(h);
 if(!ok)return false;device::EndpointBaseline x;if(!Decode(b,&x))return false;*out=std::move(x);return true;
}
bool FileEndpointBaselineStore::SaveIfAbsent(const std::wstring& id,const device::EndpointBaseline& x){
 if(!CreateDirectoryW(state_directory_.c_str(),nullptr)&&GetLastError()!=ERROR_ALREADY_EXISTS)return false;
 DWORD attr=GetFileAttributesW(state_directory_.c_str());if(attr==INVALID_FILE_ATTRIBUTES||(attr&FILE_ATTRIBUTE_DIRECTORY)==0)return false;
 std::wstring path;if(!FileFor(id,&path,state_directory_))return false;
 // SaveIfAbsent is intentionally idempotent: once an endpoint has a baseline,
 // later callers must not validate or serialize a replacement candidate at all.
 // This preserves the first pre-Attach image even if a later caller supplies an
 // incomplete snapshot. The final no-replace publish below still handles races.
 const auto existing_baseline = [&]() -> int {
  const DWORD attributes = GetFileAttributesW(path.c_str());
  if (attributes == INVALID_FILE_ATTRIBUTES) {
   const DWORD error = GetLastError();
   return (error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND) ? 0 : -1;
  }
  if ((attributes & FILE_ATTRIBUTE_DIRECTORY) != 0 ||
      (attributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0) return -1;
  return 1;
 };
 const int existing = existing_baseline();
 if (existing > 0) return true;
 if (existing < 0) return false;
 if(x.fx_key_existed != !x.fx_key_class.empty() || x.fx_key_class.size()>255 ||
    !x.registry_tree.captured || x.fx_key_existed !=
    !x.registry_tree.fx_properties_keys.empty()) return false;
 const device::RegistryKeyTreeSnapshot* root=nullptr;
 for(const auto& node:x.registry_tree.fx_properties_keys) {
  if(node.relative_path.empty()) {
   if(root) return false;
   root=&node;
  }
 }
 if(x.fx_key_existed != (root != nullptr) ||
    (root && (!root->exists || root->class_name != x.fx_key_class))) return false;
 std::vector<BYTE>b(kMagic,kMagic+sizeof(kMagic));b.push_back(x.fx_key_existed?1:0);
 PutString(b,x.fx_key_class);
 if(!PutSecurity(b,x.device_key_security)||!PutSecurity(b,x.fx_key_security))return false;
 PutValue(b,x.endpoint_effect);PutValue(b,x.association);PutValue(b,x.composite_fx);
 PutNamedValues(b,x.fx_values);b.push_back(x.fx_values_captured?1:0);
 if(!PutTree(b,x.registry_tree)||b.size()>kMaxBytes)return false;
 // Write to a unique sibling file and publish it atomically. A process or
 // power interruption must not leave a truncated .mbbase file that blocks
 // future Attach attempts from reading the original endpoint baseline.
 GUID temporary_id{};
 if (FAILED(CoCreateGuid(&temporary_id))) return false;
 wchar_t temporary_guid[40]{};
 if (!StringFromGUID2(temporary_id, temporary_guid, 40)) return false;
 const std::wstring temporary_path =
     path + L"." + temporary_guid + L".tmp";
 HANDLE h = CreateFileW(temporary_path.c_str(), GENERIC_WRITE, 0, nullptr,
                        CREATE_NEW, FILE_ATTRIBUTE_NORMAL | FILE_FLAG_WRITE_THROUGH,
                        nullptr);
 if (h == INVALID_HANDLE_VALUE) return false;
 DWORD written = 0;
 BOOL ok = WriteFile(h, b.data(), static_cast<DWORD>(b.size()),
                     &written, nullptr) && written == b.size();
 if (ok) ok = FlushFileBuffers(h);
 CloseHandle(h);
 if (!ok) {
     DeleteFileW(temporary_path.c_str());
     return false;
 }
 // MOVEFILE_REPLACE_EXISTING is intentionally omitted: the first baseline
 // wins and a concurrent Attach must never replace it.
 if (!MoveFileExW(temporary_path.c_str(), path.c_str(),
                  MOVEFILE_WRITE_THROUGH)) {
     const DWORD error = GetLastError();
     DeleteFileW(temporary_path.c_str());
     if (error == ERROR_FILE_EXISTS || error == ERROR_ALREADY_EXISTS)
         return true;
     // A concurrent publisher may win between the initial existence check
     // and MoveFileEx. Confirm that the destination is now a regular file
     // before treating this as the expected first-writer-wins outcome.
     return error == ERROR_ACCESS_DENIED && existing_baseline() > 0;
 }
 return true;
}
}
