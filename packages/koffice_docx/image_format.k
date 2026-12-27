// Read image dimensions without decompressing raster data. Only complete
// containers are embedded. All image bytes are retained without re-encoding.
namespace ooxml;
import std;
import hash;
import text.unicode;

const IMAGE_INVALID: const u8[:] = "use.office.image_invalid";
const IMAGE_PARENT: const u8[:] = "use.office.image_parent_unsupported";

root struct OfficeImage {
    data: u8[>..] = [],
    name: u8[>..] = [],
    alt: u8[>..] = [],
    format: u8[..4] = "",
    width: i64 = -1,
    height: i64 = -1,
    x: i64 = -1,
    y: i64 = -1,
}

fn image_be16(src: const u8[:], at: i64) -> i64 {
    return (src[at] as i64)*256 + src[at+1];
}

fn image_be32(src: const u8[:], at: i64) -> i64 {
    return image_be16(src,at)*65536 + image_be16(src,at+2);
}

fn png_size(src: const u8[:], width: i64&, height: i64&) -> bool {
    var pos = 8;
    var data = false;
    while pos+12 <= src.len {
        let n = image_be32(src,pos);
        let tag = src[pos+4..pos+8];
        let end = pos+8+n;
        if end+4 > src.len || hash::crc32(src[pos+4..end]) != image_be32(src,end) { return false; }
        if pos == 8 && tag != "IHDR" { return false; }
        if tag == "IHDR" {
            if n != 13 || pos != 8 { return false; }
            width = image_be32(src,pos+8);
            height = image_be32(src,pos+12);
        } else if tag == "IDAT" { data = true; }
        else if tag == "IEND" { return data && n == 0 && end+4 == src.len; }
        pos = end+4;
    }
    return false;
}

fn jpeg_size(src: const u8[:], width: i64&, height: i64&) -> bool {
    if !ends_with(src,"\xff\xd9") { return false; }
    var pos = 2;
    var scan = false;
    while pos+1 < src.len-2 {
        if src[pos] != 255 {
            if !scan { return false; }
            pos++;
            continue;
        }
        while pos < src.len && src[pos] == 255 { pos++; }
        if pos >= src.len-2 { return false; }
        let marker = src[pos];
        pos++;
        if marker == 0 || marker == 1 || marker == 216 || (scan && marker >= 208 && marker <= 215) { continue; }
        let length = image_be16(src,pos);
        if length < 2 || pos+length > src.len-2 { return false; }
        if marker >= 192 && marker <= 207 && marker != 196 && marker != 200 && marker != 204 {
            if length < 7 { return false; }
            width = image_be16(src,pos+5);
            height = image_be16(src,pos+3);
        }
        if marker == 218 { scan = true; }
        pos += length;
    }
    return scan;
}

fn gif_palette(bits: u8) -> i64 {
    if (bits & 128) == 0 { return 0; }
    return 6 << (bits & 7);
}

fn gif_size(src: const u8[:], width: i64&, height: i64&) -> bool {
    if src.len < 14 { return false; }
    width = src[6]+(src[7] as i64)*256;
    height = src[8]+(src[9] as i64)*256;
    var pos = 13+gif_palette(src[10]);
    var image = false;
    while pos < src.len {
        if src[pos] == 59 { return image && pos+1 == src.len; }
        if src[pos] == 44 {
            if pos+10 > src.len { return false; }
            pos += 11+gif_palette(src[pos+9]);
            image = true;
        } else if src[pos] == 33 { pos += 2; }
        else { return false; }
        while pos < src.len && src[pos] != 0 { pos += 1+(src[pos] as i64); }
        pos++;
    }
    return false;
}

fn image_bounds(w: i64, h: i64) -> bool {
    return w > 0 && h > 0 && w <= 100000 && h <= 100000 && w*h <= 500000000;
}

fn image_metadata(text: const u8[:], limit: i64) -> bool {
    var pos = 0;
    var count = 0;
    var cp: u32 = 0;
    var width = 0;
    while pos < text.len {
        if !unicode::decode_rune(text,pos,cp,width) || cp < 32 || (cp >= 127 && cp <= 159) || cp == 65534 || cp == 65535 { return false; }
        pos += width;
        count++;
        if count > limit { return false; }
    }
    return true;
}

fn prepare_image(image: OfficeImage&) -> bool {
    let src = image.data[..];
    var width = 0;
    var height = 0;
    if starts_with(src,"\x89PNG\r\n\x1a\n") {
        if !png_size(src,width,height) { return false; }
        image.format.append("png");
    } else if starts_with(src,"\xff\xd8") {
        if !jpeg_size(src,width,height) { return false; }
        image.format.append("jpeg");
    } else if starts_with(src,"GIF87a") || starts_with(src,"GIF89a") {
        if !gif_size(src,width,height) { return false; }
        image.format.append("gif");
    } else { return false; }
    if !image_bounds(width,height) || image.width > 100000 || image.height > 100000 { return false; }
    if image.width < 0 && image.height < 0 { image.width = 576; }
    if image.width < 0 { image.width = max(1,(image.height*width+height/2)/height); }
    if image.height < 0 { image.height = max(1,(image.width*height+width/2)/width); }
    return image_bounds(image.width,image.height) && image_metadata(image.name[..],255) && image_metadata(image.alt[..],32767);
}
