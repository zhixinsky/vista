import type { Metadata } from "next";
import { TransferForm } from "./transfer-form";

export const metadata: Metadata = {
  title: "上传车机壁纸 · CarVista",
  robots: { index: false, follow: false },
  referrer: "no-referrer",
};

export default function Page() {
  return <TransferForm />;
}
