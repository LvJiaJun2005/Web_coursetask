package com.webcoursetask.platform.auth;
import org.junit.jupiter.api.Test;
import static org.junit.jupiter.api.Assertions.*;
class TotpTest {
 @Test void standardVector(){
  byte[] seed="12345678901234567890".getBytes(java.nio.charset.StandardCharsets.US_ASCII);
  assertEquals("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ",Totp.base32(seed));
  assertEquals(1L,Totp.match(seed,"287082",59));
  assertEquals(-1L,Totp.match(seed,"287082",120));
  assertEquals(-1L,Totp.match(seed,null,59));
 }
 @Test void secretIsBoundToUser(){
  var otp=new Totp("ab".repeat(32));
  byte[] seed=otp.randomBytes(20),cipher=otp.crypt(1,seed,true);
  assertArrayEquals(seed,otp.crypt(1,cipher,false));
  assertThrows(IllegalStateException.class,()->otp.crypt(2,cipher,false));
  cipher[13]^=1;
  assertThrows(IllegalStateException.class,()->otp.crypt(1,cipher,false));
 }
}
