import { useEffect, useState } from "react";

export function Timer({ userId }: { userId: string }) {
  const [seconds, setSeconds] = useState(0);
  const [name, setName] = useState<any>(null);

  useEffect(() => {
    setInterval(() => setSeconds((s) => s + 1), 1000);
  }, []);

  useEffect(() => {
    fetch(`/api/users/${userId}`)
      .then((r) => r.json())
      .then((u) => setName(u.name));
  }, [userId]);

  return <div dangerouslySetInnerHTML={{ __html: `${name} - ${seconds}s` }} />;
}
