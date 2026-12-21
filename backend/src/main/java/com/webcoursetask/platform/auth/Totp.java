package com.webcoursetask.platform.auth;

import javax.crypto.Cipher;
import javax.crypto.Mac;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.HexFormat;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;

@Component
public final class Totp {
    private final SecureRandom random = new SecureRandom();
    private final byte[] key;

    public Totp(@Value("${TOTP_MASTER_KEY:}") String hex) {
        key = HexFormat.of().parseHex(hex);
        if (key.length != 0 && key.length != 32) throw new IllegalStateException("Invalid TOTP key");
    }

    @org.springframework.beans.factory.annotation.Autowired
    void checkProduction(org.springframework.core.env.Environment env) {
        if(env.matchesProfiles("prod") && key.length!=32) throw new IllegalStateException("Missing production TOTP key");
    }

    byte[] randomBytes(int size) {
        byte[] bytes = new byte[size];
        random.nextBytes(bytes);
        return bytes;
    }

    static String base32(byte[] bytes) {
        StringBuilder out = new StringBuilder();
        int acc=0, bits=0;
        for (byte b:bytes) {
            acc=(acc<<8)|(b&255);
            bits+=8;
            while(bits>=5) {
                bits-=5;
                out.append("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".charAt((acc>>>bits)&31));
            }
        }
        if(bits!=0)throw new IllegalArgumentException("Use a multiple of five bytes");
        return out.toString();
    }

    static byte[] hash(String text) {
        try {
            return MessageDigest.getInstance("SHA-256").digest(text.getBytes(StandardCharsets.UTF_8));
        } catch (GeneralSecurityException e) { throw new IllegalStateException(e); }
    }

    byte[] crypt(long id,byte[] input,boolean encrypt) {
        if(key.length!=32)throw new IllegalStateException("Missing TOTP key");
        try {
            byte[] iv=encrypt?randomBytes(12):java.util.Arrays.copyOf(input,12);
            Cipher cipher=Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(encrypt?Cipher.ENCRYPT_MODE:Cipher.DECRYPT_MODE,new SecretKeySpec(key,"AES"),new GCMParameterSpec(128,iv));
            cipher.updateAAD(ByteBuffer.allocate(8).putLong(id).array());
            if(!encrypt)return cipher.doFinal(input,12,input.length-12);
            byte[] data=cipher.doFinal(input);
            return ByteBuffer.allocate(12+data.length).put(iv).put(data).array();
        } catch(GeneralSecurityException e){throw new IllegalStateException("TOTP key unavailable",e);}
    }

    static long match(byte[] seed,String code,long now) {
        if(code==null||!code.matches("[0-9]{6}"))return -1;
        try {
            Mac mac=Mac.getInstance("HmacSHA1");
            mac.init(new SecretKeySpec(seed,"HmacSHA1"));
            for(long step=now/30-1;step<=now/30+1;step++){
                byte[] out=mac.doFinal(ByteBuffer.allocate(8).putLong(step).array());
                int truncated=ByteBuffer.wrap(out,out[out.length-1]&15,4).getInt()&0x7fffffff;
                if(truncated%1000000==Integer.parseInt(code))return step;
            }
            return -1;
        }catch(GeneralSecurityException e){throw new IllegalStateException(e);}
    }
}
