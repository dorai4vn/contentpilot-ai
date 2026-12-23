import { Skeleton } from "../../_components/ui";

export default function Loading() {
  return <div className="module-page space-y-3" data-testid="an-loading" aria-busy="true"><Skeleton className="h-8 w-48" /><Skeleton className="h-24 w-full" /><Skeleton className="h-48 w-full" /></div>;
}
