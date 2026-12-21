import html2canvas from 'html2canvas';
import { jsPDF } from 'jspdf';

interface ExportPDFOptions {
  filename?: string;
  /**
   * 背景色，默认 #ffffff。
   * html2canvas 在元素本身透明时使用此颜色作为画布底色。
   */
  backgroundColor?: string;
}

/**
 * 把任意 DOM 元素导出为 PDF。
 *
 * 实现要点（修复记录）：
 * 1. 直接对原 DOM 截图，不使用 iframe 隔离 —— iframe 会切断 Tailwind v4 的
 *    oklab() 颜色函数、自定义 CSS 变量、SVG <use> 引用，导致卦象的朱雀/青龙
 *    颜色、变爻红、用神蓝、背景渐变全部丢失。
 * 2. html2canvas 输出的画布远高于单张 A4，本实现按"宽度适应 A4 横向，高度按
 *    原图比例自适应"输出单页 PDF，避免长内容被压扁到左 1/3、文字模糊。
 * 3. scale=2 + image/jpeg quality=0.95，兼顾清晰度与文件体积。
 * 4. 等待 document.fonts.ready 后再截图，确保 CJK 字体加载完成。
 * 5. useCORS + allowTaint 兼容跨域图片（如远程封面图）。
 */
export async function exportElementToPDF(
  element: HTMLElement,
  filename: string = '命盘分析',
  options: ExportPDFOptions = {},
): Promise<void> {
  if (typeof window === 'undefined') {
    throw new Error('PDF export is only available in browser environment');
  }
  if (!element) {
    throw new Error('PDF export: target element is empty');
  }

  // 等字体加载完成，避免中文出现方框
  try {
    if (typeof (document as Document & { fonts?: { ready?: Promise<unknown> } }).fonts?.ready?.then === 'function') {
      await (document as Document & { fonts: { ready: Promise<unknown> } }).fonts.ready;
    }
  } catch {
    // 忽略字体等待失败
  }

  // 给被截图元素一个白色兜底底色，避免透明元素在 canvas 上呈黑
  const originalBg = element.style.backgroundColor;
  if (!originalBg || originalBg === 'transparent' || originalBg === '') {
    element.style.backgroundColor = options.backgroundColor || '#ffffff';
  }

  let canvas: HTMLCanvasElement;
  try {
    canvas = await html2canvas(element, {
      scale: 2,
      useCORS: true,
      allowTaint: true,
      backgroundColor: options.backgroundColor || '#ffffff',
      logging: false,
      // windowWidth 强制与元素宽度一致，避免在窄屏上重复布局导致元素被切碎
      windowWidth: element.scrollWidth,
      windowHeight: element.scrollHeight,
      width: element.scrollWidth,
      height: element.scrollHeight,
      onclone: (clonedDoc) => {
        // 解除 oklab 颜色可能导致的 html2canvas 解析失败（解析器尚不支持 oklab）
        clonedDoc.querySelectorAll<HTMLElement>('*').forEach((el) => {
          const inline = el.getAttribute('style');
          if (inline && /oklab/i.test(inline)) {
            el.setAttribute('style', inline.replace(/oklab\([^)]*\)/g, '#333333'));
          }
        });
      },
    });
  } finally {
    element.style.backgroundColor = originalBg;
  }

  const imgData = canvas.toDataURL('image/jpeg', 0.95);

  // 按内容长宽比选方向：宽 >= 高用 landscape，否则 portrait
  const isLandscape = canvas.width >= canvas.height;
  const pdf = new jsPDF({
    orientation: isLandscape ? 'landscape' : 'portrait',
    unit: 'mm',
    format: 'a4',
  });

  const pageWidth = pdf.internal.pageSize.getWidth();
  const pageHeight = pdf.internal.pageSize.getHeight();

  // 把画布按宽适配，保留原始长宽比
  const ratio = pageWidth / canvas.width;
  const finalWidth = pageWidth;
  const finalHeight = canvas.height * ratio;

  if (finalHeight <= pageHeight) {
    pdf.addImage(imgData, 'JPEG', 0, 0, finalWidth, finalHeight);
  } else {
    // 极少数超长页面（高度远超 A4 宽 * 长宽比）：按 A4 长边切分多页，避免被压扁
    let remainingHeight = canvas.height;
    let yOffset = 0;
    const sliceCanvasHeight = (pageHeight / pageWidth) * canvas.width;

    while (remainingHeight > 0) {
      const sliceHeight = Math.min(sliceCanvasHeight, remainingHeight);
      const slice = document.createElement('canvas');
      slice.width = canvas.width;
      slice.height = sliceHeight;
      const ctx = slice.getContext('2d');
      if (!ctx) throw new Error('PDF export: cannot acquire 2d context');
      ctx.fillStyle = options.backgroundColor || '#ffffff';
      ctx.fillRect(0, 0, slice.width, slice.height);
      ctx.drawImage(
        canvas,
        0, yOffset, canvas.width, sliceHeight,
        0, 0, canvas.width, sliceHeight,
      );
      const sliceData = slice.toDataURL('image/jpeg', 0.95);
      pdf.addImage(sliceData, 'JPEG', 0, 0, finalWidth, (sliceHeight / canvas.width) * finalWidth);
      remainingHeight -= sliceHeight;
      yOffset += sliceHeight;
      if (remainingHeight > 0) pdf.addPage();
    }
  }

  pdf.save(`${filename}.pdf`);
}